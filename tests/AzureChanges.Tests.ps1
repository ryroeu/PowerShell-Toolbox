[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares request fixtures across setup and test blocks.')]
param()

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
    function Get-AzureScriptContext {
        param([string[]]$Modules)
        @{
            Modules = $Modules
            Account = @{ Id = 'operator' }
            Tenant = @{ Id = 'tenant-a' }
            Subscription = @{ Id = $script:subscription }
            Environment = @{ StorageEndpointSuffix = 'example.org' }
        }
    }
}

Describe 'Azure catalog' {
    It 'exposes the service tools and their inputs independently of installed Az modules' {
        $tools = @($script:ToolboxCatalog | Where-Object Category -EQ Azure)
        $tools.Count | Should -Be 23
        @($tools.Group | Sort-Object -Unique).Count | Should -Be 9
        ($tools | Where-Object Risk -EQ Disruptive).Command | Sort-Object | Should -Be 'Stop-AzureVMByTag', 'Sync-AzureStorageDirectory'
        foreach ($tool in $tools) {
            $tool.Module | Should -Contain 'Az.Accounts'
            $tool.Platform | Should -Be 'Windows', 'Linux', 'MacOS'
            foreach ($field in Get-ToolboxParameter -Command $tool.Command) {
                $field.Description | Should -Not -BeNullOrEmpty
                $field.Name | Should -Not -BeIn 'ExpectedPreviewHash', 'Yes'
            }
        }
    }

    It 'previews by default and requires reviewed arguments to apply a change' {
        foreach ($command in 'Stop-AzureVMByTag', 'Sync-AzureStorageDirectory') {
            $plan = Get-ToolboxRunPlan $command @{}
            $plan.PreviewOnly | Should -BeTrue
            $plan.Argument.Execute | Should -Not -BeTrue
        }
        { Stop-AzureVMByTag -Tag 'Tag=Test' -Execute } | Should -Throw '*Get-ToolboxRunPlan*'
        { Sync-AzureStorageDirectory -Source $TestDrive -Account storage -Container uploads -Execute } | Should -Throw '*Get-ToolboxRunPlan*'
    }
}

Describe 'Deallocation by tag' {
    BeforeAll {
        function Get-AzVM {
            param($ResourceId, [switch]$Status, $DefaultProfile, $ResourceGroupName)
            $DefaultProfile.Modules | Should -Contain 'Az.Compute'
            if ($Status) {
                $code = if ($ResourceId -eq 'off') { 'PowerState/deallocated' } else { 'PowerState/running' }
                return @{ Statuses = @([pscustomobject]@{ Code = $code }) }
            }
            if ($ResourceId) { return @{ VmId = $script:currentId; Tags = $script:currentTag; Id = $ResourceId } }
            if ($ResourceGroupName -ne 'lab') { throw 'Expected a scoped query.' }
            foreach ($id in 'target', 'off', 'wrongKey', 'wrongValue') {
                $tags = switch ($id) {
                    'wrongKey' { @{ env = 'Lab=A' } }
                    'wrongValue' { @{ Env = 'lab=A' } }
                    default { @{ Env = 'Lab=A' } }
                }
                [pscustomobject]@{ Name = $id; Id = $id; ResourceGroupName = 'lab'; VmId = $id; Tags = $tags }
            }
        }
        function Stop-AzVM {
            param($Id, $DefaultProfile, [switch]$Force, [switch]$Confirm)
            $DefaultProfile.Subscription.Id | Should -Be 'sub-a'
            $Force | Should -BeTrue
            $Confirm | Should -BeFalse
            $script:stopped.Add($Id)
            @{ Status = 'Succeeded' }
        }
    }
    BeforeEach {
        $script:subscription = 'sub-a'
        $script:currentId = 'target'
        $script:currentTag = @{ Env = 'Lab=A' }
        $script:stopped = [Collections.Generic.List[string]]::new()
        $request = @{ Tag = 'Env=Lab=A'; ResourceGroup = 'lab'; Execute = $true }
    }

    It 'selects only running VMs with an ordinal key and value match and applies the reviewed target' {
        $plan = Get-ToolboxRunPlan Stop-AzureVMByTag $request
        $plan.Summary | Should -Match 'operator.*tenant-a.*sub-a'
        $plan.Summary | Should -Match 'lab/target'
        $plan.Summary | Should -Not -Match 'lab/(wrong|off)'
        $script:stopped.Count | Should -Be 0
        $bound = $plan.Argument
        (Stop-AzureVMByTag @bound).Status | Should -Be 'Succeeded'
        $script:stopped | Should -Be 'target'
    }

    It 'refuses a different subscription and skips a replaced or retagged VM on the final check' {
        $bound = (Get-ToolboxRunPlan Stop-AzureVMByTag $request).Argument
        $script:subscription = 'sub-b'
        { Stop-AzureVMByTag @bound } | Should -Throw '*changed*'
        $script:subscription = 'sub-a'
        $script:currentId = 'replacement'
        Stop-AzureVMByTag @bound -WarningAction SilentlyContinue
        $script:currentId = 'target'
        $script:currentTag = @{ Env = 'production' }
        Stop-AzureVMByTag @bound -WarningAction SilentlyContinue
        $script:stopped.Count | Should -Be 0
    }

    It 'rejects a wildcard group or an empty selection before confirmation' {
        { Stop-AzureVMByTag -Tag 'Env=Lab' -ResourceGroup '*' } | Should -Throw
        $request.Tag = 'Env=Other'
        { Get-ToolboxRunPlan Stop-AzureVMByTag $request } | Should -Throw '*No running*'
        $script:stopped.Count | Should -Be 0
    }

    It 'shows the matched VMs before the terminal RUN prompt and cancels without stopping any' {
        Mock Read-ToolboxArgument { @{ Tag = 'Env=Lab=A'; ResourceGroup = 'lab'; Execute = $true } }
        Mock Write-ToolboxHeader {}
        Mock Write-Host {}
        Mock Read-ToolboxLine { '' }
        Invoke-ToolboxMenuTool ($script:ToolboxCatalog | Where-Object Command -EQ Stop-AzureVMByTag)
        Should -Invoke Write-Host -ParameterFilter { $Object -match 'lab/target' }
        Should -Invoke Read-ToolboxLine -ParameterFilter { $Prompt -match 'Type RUN' }
        $script:stopped.Count | Should -Be 0
    }
}

Describe 'Azure Blob Storage sync' {
    BeforeAll {
        function Invoke-AzureBlobSync {
            param($Context, $Source, $Target, [switch]$Delete, [switch]$Apply)
            $script:syncCalls.Add($PSBoundParameters)
            if (-not $Apply) { return $script:dryRunText }
            'Synced'
        }
    }
    BeforeEach {
        $script:subscription = 'sub-a'
        $script:syncCalls = [Collections.Generic.List[object]]::new()
        $script:dryRunText = "INFO: Scanning`nDRYRUN: copy new.txt to uploads`nDRYRUN: remove old.txt"
        $request = @{ Source = $TestDrive; Account = 'storage'; Container = 'uploads'; Destination = 'daily/my data' }
    }

    It 'previews the cloud endpoint with escaped paths and no implicit deletion' {
        $result = Sync-AzureStorageDirectory @request
        $result.Target | Should -Be 'https://storage.blob.example.org/uploads/daily/my%20data'
        $result.Delete | Should -BeFalse
        $script:syncCalls.Count | Should -Be 1
        $script:syncCalls[0].Apply | Should -Not -BeTrue
    }

    It 'checks the reviewed actions again before applying the sync' {
        $request.Delete = $request.Execute = $true
        $plan = Get-ToolboxRunPlan Sync-AzureStorageDirectory $request
        $plan.Summary | Should -Match 'DRYRUN: remove old.txt'
        $plan.Summary | Should -Match 'Delete destination-only blobs: True'
        $bound = $plan.Argument
        $script:dryRunText = "DRYRUN: remove old.txt`r`nDRYRUN: copy new.txt to uploads"
        Sync-AzureStorageDirectory @bound | Should -Be 'Synced'
        $script:syncCalls.Count | Should -Be 3
        $script:syncCalls[0].Apply | Should -Not -BeTrue
        $script:syncCalls[1].Apply | Should -Not -BeTrue
        $script:syncCalls[2].Apply | Should -BeTrue
        $script:syncCalls[2].Delete | Should -BeTrue
    }

    It 'blocks a different destination, new delete option, changed action list or unsuccessful dry run' {
        $request.Execute = $true
        $bound = (Get-ToolboxRunPlan Sync-AzureStorageDirectory $request).Argument
        $bound.Container = 'other'
        { Sync-AzureStorageDirectory @bound } | Should -Throw '*changed*'
        $bound.Container = 'uploads'
        { Sync-AzureStorageDirectory @bound -Delete } | Should -Throw '*changed*'
        $script:dryRunText = 'DRYRUN: copy another file'
        { Sync-AzureStorageDirectory @bound } | Should -Throw '*changed*'
        $script:dryRunText = 'INFO: No files to transfer'
        { Get-ToolboxRunPlan Sync-AzureStorageDirectory $request } | Should -Throw '*no dry-run actions*'
        $script:syncCalls | Where-Object { $_.Apply } | Should -BeNullOrEmpty
        function Invoke-AzureBlobSync { throw 'AzCopy failed' }
        { Sync-AzureStorageDirectory @bound } | Should -Throw '*AzCopy failed*'
    }

    It 'rejects traversal, query and fragment paths before starting AzCopy' {
        foreach ($destination in '../outside', 'x/./y', 'x//y', '/root', 'x?sig=foo', 'x#y', 'x\y') {
            $request.Destination = $destination
            { Sync-AzureStorageDirectory @request } | Should -Throw '*relative destination*'
        }
        $script:syncCalls.Count | Should -Be 0
    }
}
