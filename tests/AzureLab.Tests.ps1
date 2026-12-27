[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares setup variables across test blocks.')]
param()

# Offline only. No Azure credentials, network or Windows modules are needed.
Describe 'Disposable Windows Server lab' {
    BeforeAll {
        $base = Join-Path $PSScriptRoot azure
        $entry = Join-Path $base Invoke-ToolboxLab.ps1
        . "$base/Transport.ps1"
        . "$base/Runner.ps1"
        . "$base/Plan.ps1"
        . "$base/guest/Checks.ps1"
        . "$base/guest/Identity.ps1"
        $subscription = '00000000-0000-0000-0000-000000000001'
        $plan = Get-LabPlan
        function az { throw 'Offline tests forbid Azure CLI access.' }

        function New-TestPacket {
            param([string]$Suite)
            $rows = foreach ($case in $Lab.Plan.Cases | Where-Object Suite -EQ $Suite) {
                @{ Command = $case.Command; Status = if ($case.Planned) { 'Passed' } else { 'Skipped' }; Detail = 'Simulated' }
            }
            @{ LabId = $Lab.Id; Machine = $Lab.Suites[$Suite]; Suite = $Suite; Results = @($rows); Error = '' }
        }

        # Simulate the CLI boundary, including the real package generation, polling and report paths.
        function Invoke-LabAz {
            param([string[]]$Arguments, [hashtable]$Body)
            $operation = if ($Arguments[0] -eq 'stack') { $Arguments[0..2] -join ' ' } else { $Arguments[0..1] -join ' ' }
            $fake.Operations.Add($operation)
            switch ($operation) {
                'account show' { return $fake.Account }
                'group show' { return $fake.Group }
                'stack group list' { return [int]$fake.Exists }
                'resource list' { return [int]($fake.Exists -or $fake.Leftover) }
                'stack group delete' {
                    if ('deleteResources' -notin $Arguments -or $Lab.Stack -notin $Arguments) { throw 'Incorrect stack deletion' }
                    $fake.Exists = $false
                }
                'stack group create' {
                    $fake.Exists = $true
                    $fake.Deployment = $Body
                    if ($fake.FailDeployment) { throw 'Synthetic deployment failure' }
                }
                'vm list-usage' {
                    @{ name = @{ value = 'cores' }; limit = 12; currentValue = 6 }
                    @{ name = @{ value = 'standardDav6Family' }; limit = $fake.FamilyLimit; currentValue = 2 }
                    @{ name = @{ value = 'standardEBSv5Family' }; limit = $fake.HostLimit; currentValue = 0 }
                }
                'vm restart' {
                    if ($Arguments[5] -eq "$($Lab.Stack)-DC01") { $fake.Restarted = $true }
                }
                'vm deallocate' {
                    $fake.Deallocated.Add($Arguments[5])
                    $fake.Events.Add("deallocate $($Arguments[5])")
                }
                'vm start' {
                    if ($Arguments[5] -notin $fake.Deallocated) { throw 'VM was not deallocated.' }
                    $fake.Events.Add("start $($Arguments[5])")
                }
                'vm get-instance-view' {
                    if ($Arguments[-1] -like '*PowerState/*') {
                        if ($Arguments[5] -in $fake.Deallocated -and -not $fake.PowerMismatch) { return 'PowerState/deallocated' }
                        return 'PowerState/running'
                    }
                    return 'ProvisioningState/succeeded'
                }
                'rest --method' {
                    if ($Arguments[4] -like '*/deploymentStacks/*') { return $fake.Stack }
                    if ($Arguments[2] -eq 'get' -and $fake.LoseRead) {
                        $fake.LoseRead = $false
                        throw 'Transient polling failure'
                    }
                    $step = $Arguments[4].Split('/')[-1].Split('?')[0]
                    if ($step -eq 'Forest' -and -not $fake.Restarted) { throw 'Forest creation requires the post-install reboot.' }
                    if ($Arguments[2] -eq 'put') {
                        $fake.Events.Add($step)
                        $fake.Requests.Add($Body)
                        $tokens = $errors = $null
                        $null = [Management.Automation.Language.Parser]::ParseInput($Body.properties.source.script, [ref]$tokens, [ref]$errors)
                        if ($errors) { throw $errors[0] }
                        return
                    }
                    $view = @{ executionState = 'Succeeded'; exitCode = 0; output = 'LABOK' }
                    if ($step -eq $fake.FailStep) { $view.exitCode = 1 }
                    if ($Lab.Suites.Contains($step)) {
                        $packet = New-TestPacket $step
                        if ($step -eq 'SeedAging' -and $fake.InvalidSeed) { $packet.Error = 'Synthetic seed error' }
                        $encoded = ConvertTo-LabPacket $packet
                        $view.output = "LABRESULT=$encoded" + [Environment]::NewLine + 'LABOK'
                    }
                    return @{ properties = @{ provisioningState = 'Succeeded'; instanceView = $view } }
                }
                default { throw "Unexpected CLI operation $operation" }
            }
        }
    }

    BeforeEach {
        Mock Start-Sleep {}
        Mock Write-Host {}
        Mock Write-Warning {}
        $Lab = New-LabContext -Id 'abcdef012345' -Subscription $subscription -Plan (Get-LabPlan)
        $Lab.Path = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $resourceBase = "/subscriptions/$subscription/resourceGroups/ryroeu"
        $fake = @{
            Account = @{ id = $subscription; name = 'ryroeu'; state = 'Enabled'; environmentName = 'AzureCloud' }
            Group = @{ id = $resourceBase }
            Stack = @{
                id = "$resourceBase/providers/Microsoft.Resources/deploymentStacks/$($Lab.Stack)"
                tags = @{ toolboxLabId = $Lab.Id; purpose = 'PowerShellToolboxTests' }
                properties = @{
                    provisioningState = 'Succeeded'
                    resources = @(foreach ($vm in 'DC01', 'DC02', 'SRV01') {
                        @{ id = "$resourceBase/providers/Microsoft.Compute/virtualMachines/$($Lab.Stack)-$vm"; status = 'managed' }
                    })
                }
            }
            Operations = [Collections.Generic.List[string]]::new()
            Events = [Collections.Generic.List[string]]::new()
            Deallocated = [Collections.Generic.List[string]]::new()
            Requests = [Collections.Generic.List[object]]::new()
            FamilyLimit = 8
            HostLimit = 2
            Exists = $false
        }
    }

    It 'defaults to a local plan and rejects ambiguous activation' {
        $summary = & $entry
        ($summary | Where-Object Name -EQ Planned).Count | Should -Be 86
        $list = & $entry -List
        $list.Count | Should -Be $plan.Tools.Count
        $list.Where({ $_.ServerGap }).Count | Should -Be 69
        $list.Where({ $_.ServerGap -and $_.Coverage -eq 'Planned' }).Count | Should -Be 59
        $list.Status | Sort-Object -Unique | Should -Be 'NotRun'
        { & $entry -Run:$false -SubscriptionId $subscription } | Should -Throw '*requires -Run*'
        { & $entry -RemoveLabId 'another-group' -SubscriptionId $subscription } | Should -Throw
        $fake.Operations.Count | Should -Be 0
    }

    It 'checks real tool names and assertions for every planned guest case' {
        $root = Split-Path $PSScriptRoot -Parent
        $tokens = $errors = $null
        $source = [Management.Automation.Language.Parser]::ParseFile("$root/AdminToolbox.ps1", [ref]$tokens, [ref]$errors)
        $functions = $source.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)
        foreach ($suite in $plan.Suites.Keys) {
            $ast = [Management.Automation.Language.Parser]::ParseFile("$base/guest/$suite.ps1", [ref]$tokens, [ref]$errors)
            $calls = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-LabCheck' }, $true)
            foreach ($call in $calls) {
                $name = $call.CommandElements[2].Value
                $functions.Name | Should -Contain $name
                $commands = $call.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)
                $commands.GetCommandName() | Should -Contain 'Assert-Lab'
                $commands.GetCommandName() | Should -Contain $name
            }
        }
    }

    It 'lists exactly the 21 non-Wi-Fi partial checks offline and rejects mixed modes' {
        $commands = @(
            'Connect-VpnProfile', 'Remove-StoreApp', 'Repair-WmiRepository', 'Restart-RemoteComputer',
            'Restart-ToStartupOption', 'Reset-WindowsUpdateCache', 'Add-UpdateToImage', 'Install-LatestPowerShell',
            'Get-SqlInstance', 'Install-ProductKey', 'Set-ImageProductKey', 'New-UnattendedSetup',
            'Add-WindowsComponent', 'Remove-WindowsComponent', 'Add-ServerManagementTool', 'Get-LapsCoverage',
            'Get-CertificateTemplateRisk', 'Unlock-DirectoryUser', 'Get-InactiveDirectoryComputer',
            'Remove-StaleDnsRecord', 'Register-DnsName'
        )
        $partial = Get-LabPlan -Partial
        $partial.Cases.Suite | Should -Not -Contain 'Promote'
        $partial.Cases.Command -match 'WiFi' | Should -BeNullOrEmpty
        $partial.Cases.Where({ $_.Suite -eq 'Join' }).Count | Should -Be 2
        $list = & $entry -Partial -List
        $list.Count | Should -Be 21
        Compare-Object $commands $list.Command -CaseSensitive | Should -BeNullOrEmpty
        $list.Status | Sort-Object -Unique | Should -Be 'NotRun'
        $summary = & $entry -Partial
        ($summary | Where-Object Name -EQ Planned).Count | Should -Be 21
        { & $entry -Partial -SnippetRoot $TestDrive } | Should -Throw '*different lab configurations*'
        { & $entry -Partial -Run:$false -SubscriptionId $subscription } | Should -Throw '*requires -Run*'
        $fake.Operations.Count | Should -Be 0
    }

    It 'simulates the partial lab, limits schema access and resumes only DC01 after the aging interval' {
        $Lab.Plan = Get-LabPlan -Partial
        $Lab.Suites = $Lab.Plan.Suites
        $null = Invoke-LabRun -Lab $Lab
        $fake.Events | Should -Not -Contain 'Promote'
        $fake.Deployment.partial.value | Should -BeTrue
        $desktop = @($fake.Requests | Where-Object { $_.properties.source.script -match "phase = '(DesktopPrepare|PartialDesktop)'" })
        $desktop.Count | Should -Be 2
        $desktop.properties.protectedParameters | Should -BeNullOrEmpty
        ($fake.Events -join ',') | Should -Match 'Account,DesktopPrepare,PartialDesktop,Join'
        $update = @($fake.Requests | Where-Object { $_.properties.source.script -match "phase = 'PartialUpdate'" })
        $update.Count | Should -Be 1
        $update[0].properties.protectedParameters | Should -BeNullOrEmpty
        $fake.Events | Should -Contain 'PrepareEndpoint'
        ($fake.Events -join ',') | Should -Match 'BeginSchema,PartialDirectory,EndSchema'
        $prefix = $Lab.Stack
        ($fake.Events -join ',') | Should -Match "SeedAging,deallocate $prefix-SRV01,deallocate $prefix-DC02,deallocate $prefix-DC01,start $prefix-DC01,AgingReady,PartialAging$"
        @($fake.Operations -eq 'vm start').Count | Should -Be 1
        Should -Invoke Start-Sleep -Exactly -Times 1 -ParameterFilter { $Seconds -eq 90000 }
        $fake.Requests[-1].properties.protectedParameters | Should -BeNullOrEmpty
        $Lab.Credential | Should -BeNullOrEmpty
        $report = Get-Content "$($Lab.Path)/report.json" -Raw | ConvertFrom-Json
        $report.AgingDueUtc | Should -Not -BeNullOrEmpty
        $report.Tools.Where({ $_.Status -eq 'Passed' }).Count | Should -Be 21
        $report.Results.Count | Should -Be 23
        $report.Cleanup | Should -Be 'Deleted'
        $fake.Exists | Should -BeFalse
    }

    It 'stops before domain joins if the standalone desktop check cannot complete' {
        $Lab.Plan = Get-LabPlan -Partial
        $Lab.Suites = $Lab.Plan.Suites
        $fake.FailStep = 'PartialDesktop'
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*PartialDesktop*'
        $fake.Events | Should -Not -Contain 'Join'
        $fake.Exists | Should -BeFalse
        $Lab.Cleanup | Should -Be 'Deleted'
    }

    It 'revokes schema access on failure and refuses to wait for an invalid aging fixture' {
        $Lab.Plan = Get-LabPlan -Partial
        $Lab.Suites = $Lab.Plan.Suites
        $fake.FailStep = 'PartialDirectory'
        $fake.InvalidSeed = $true
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*Synthetic seed error*'
        ($fake.Events -join ',') | Should -Match 'BeginSchema,PartialDirectory,EndSchema'
        $fake.Operations | Should -Not -Contain 'vm deallocate'
        $fake.Operations | Should -Not -Contain 'vm start'
        Should -Invoke Start-Sleep -Exactly -Times 0 -ParameterFilter { $Seconds -ge 3600 }
        $Lab.Results.Suite | Should -Not -Contain 'PartialAging'
        $Lab.Plan.Tools.Where({ $_.Suites -eq 'PartialAging' -and $_.Status -eq 'NotRun' }).Count | Should -Be 2
        $Lab.Cleanup | Should -Be 'Deleted'
        $fake.Exists | Should -BeFalse
    }

    It 'tears down without waiting if a partial lab VM remains allocated' {
        $Lab.Plan = Get-LabPlan -Partial
        $Lab.Suites = $Lab.Plan.Suites
        $fake.PowerMismatch = $true
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*not deallocated*'
        Should -Invoke Start-Sleep -Exactly -Times 0 -ParameterFilter { $Seconds -ge 3600 }
        $fake.Operations | Should -Not -Contain 'vm start'
        $Lab.Cleanup | Should -Be 'Deleted'
        $fake.Exists | Should -BeFalse
    }

    It 'refuses to start the controller if a member is running after the aging wait' {
        $Lab.Plan = Get-LabPlan -Partial
        $Lab.Suites = $Lab.Plan.Suites
        $fake.Deallocated.Add("$($Lab.Stack)-DC01")
        $fake.Deallocated.Add("$($Lab.Stack)-DC02")
        { Start-LabAgingCheck } | Should -Throw '*SRV01 was no longer deallocated*'
        $fake.Operations | Should -Not -Contain 'vm start'
        $fake.Requests.Count | Should -Be 0
    }

    It 'rejects a guest script without an authorized lab identity' {
        $unexpected = 'Unexpected'
        { Assert-LabGuest -ComputerName $unexpected } | Should -Throw '*Invalid lab identity*'
    }

    It 'requires assertions, records failures and refuses duplicate evidence' {
        $LabResults = [Collections.Generic.List[object]]::new()
        Invoke-LabCheck -Command 'A' -Test { Assert-Lab $true 'ok' }
        Invoke-LabCheck -Command 'B' -Test { throw 'synthetic failure' }
        Invoke-LabCheck -Command 'C' -Test { 'output alone is insufficient' }
        Skip-LabCheck -Command 'D' -Reason 'unsupported'
        ($LabResults.Status -join ',') | Should -Be 'Passed,Failed,Failed,Skipped'
        { Invoke-LabCheck -Command 'A' -Test {} } | Should -Throw '*Duplicate*'
    }

    It 'rejects missing, misdirected, duplicate and incomplete reports' {
        { Read-LabPacket 'truncated' Controllers } | Should -Throw
        $report = New-TestPacket Controllers
        $report.Machine = 'SRV01'
        { Read-LabPacket ('LABRESULT=' + (ConvertTo-LabPacket $report)) Controllers } | Should -Throw '*identity*'
        $report.Machine = 'DC01'
        $report.Results = @($report.Results[0], $report.Results[0])
        { Read-LabPacket ('LABRESULT=' + (ConvertTo-LabPacket $report)) Controllers } | Should -Throw '*Invalid*'
        $report.Results = @($report.Results[0])
        { Read-LabPacket ('LABRESULT=' + (ConvertTo-LabPacket $report)) Controllers } | Should -Throw '*Incomplete*'
    }

    It 'runs all phases against a fake CLI, preserves evidence and confirms teardown' {
        $fake.LoseRead = $true
        $null = Invoke-LabRun -Lab $Lab
        $Lab.Cleanup | Should -Be 'Deleted'
        $fake.Exists | Should -BeFalse
        $fake.Requests.Count | Should -BeGreaterThan 20
        $passwords = $fake.Deployment.adminPasswords.value.Values
        @($passwords | Sort-Object -Unique).Count | Should -Be 3
        $output = Get-Content "$($Lab.Path)/report.json" -Raw
        $report = $output | ConvertFrom-Json
        @($report.Tools | Where-Object Status -EQ Passed).Count | Should -Be 86
        @($report.Tools | Where-Object Status -EQ Skipped).Count | Should -Be 10
        $report.Results.Count | Should -Be $Lab.Plan.Cases.Count
        @(Import-Csv "$($Lab.Path)/coverage.csv").Count | Should -Be $plan.Tools.Count
        $fake.Requests.properties.runAsPassword | Should -BeNullOrEmpty
        $scripts = $fake.Requests.properties.source.script -join ' '
        $scripts | Should -Match 'Unregister-ScheduledTask'
        $scripts | Should -Match 'NamedPipeServerStream'
        foreach ($secret in @($passwords) + @($fake.Requests.properties.protectedParameters.value)) {
            if ($secret) {
                $output.Contains($secret) | Should -BeFalse
                $scripts.Contains($secret) | Should -BeFalse
            }
        }
    }

    It 'binds each planned standalone script to a reviewed file and an assertion' {
        $manifest = @(Get-Content "$base/snippets.sha256" | ForEach-Object { ($_ -split '  ')[1] })
        $seen = @()
        foreach ($suite in Get-ChildItem "$base/guest" -Filter '*Snippets.ps1') {
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile($suite.FullName, [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty
            $checks = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-LabCheck' }, $true)
            foreach ($check in $checks) {
                $path = $check.CommandElements[2].Value
                $commands = $check.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)
                $commands.GetCommandName() | Should -Contain 'Assert-Lab'
                $calls = @($commands | Where-Object { $_.GetCommandName() -eq 'Invoke-SnippetFile' })
                $calls.Count | Should -BeGreaterThan 0
                foreach ($call in $calls) { $call.CommandElements[2].Value | Should -BeExactly $path }
                $seen += $path
            }
        }
        Compare-Object $seen $manifest | Should -BeNullOrEmpty
    }

    It 'runs standalone scripts last and writes separate reports with the same lab ID' -Skip:(-not (Test-Path "$PSScriptRoot/../../powershell/ActiveDirectory/ADUsersGet.ps1")) {
        $Lab.Plan = Get-LabPlan -SnippetRoot "$PSScriptRoot/../../powershell"
        $Lab.Suites = $Lab.Plan.Suites
        $null = Invoke-LabRun -Lab $Lab
        $Lab.Cleanup | Should -Be 'Deleted'
        $reports = Get-Content "$($Lab.Path)/report.json" -Raw | ConvertFrom-Json
        $standalone = Get-Content "$($Lab.Path)/snippets.json" -Raw | ConvertFrom-Json
        $reports.LabId | Should -Be $standalone.LabId
        $reports.Results.Suite | Should -Not -Contain 'ADSnippets'
        $reports.Results.Count | Should -Be $plan.Cases.Count
        $Lab.Results[$reports.Results.Count].Suite | Should -Be 'AuditSnippets'
        $standalone.Snippets.Where({ $_.Status -eq 'Passed' }).Count | Should -Be 119
        $standalone.Snippets.Where({ $_.Status -eq 'Skipped' }).Count | Should -Be 37
        $standalone.Snippets.Count | Should -Be $Lab.Plan.Snippets.Count
    }

    It 'rejects a switched file, a changed source or an unapproved path' {
        $Command = 'Demo/One.ps1'
        { Invoke-SnippetFile -Path 'Demo/Two.ps1' } | Should -Throw '*current reviewed*'
        $Command = '../One.ps1'
        { Invoke-SnippetFile -Path $Command } | Should -Throw '*current reviewed*'
        $null = New-Item -ItemType Directory -Path "$TestDrive/Database" -Force
        Set-Content "$TestDrive/Database/GetSQLVersion.ps1" 'throw "should never run"'
        { Get-SnippetInventory -Root $TestDrive } | Should -Throw '*has changed*'
    }

    It 'keeps partial records and deletes the lab if post-reboot join verification fails' {
        $fake.FailStep = 'Ready'
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*Ready*'
        $Lab.Results.Count | Should -Be 1
        $Lab.Results[0].Status | Should -Be 'Failed'
        $Lab.Cleanup | Should -Be 'Deleted'
    }

    It 'keeps the existing test evidence and tears down if the nested host never becomes ready' {
        $fake.FailStep = 'HyperVReady'
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*HyperVReady*'
        $Lab.Cleanup | Should -Be 'Deleted'
        $Lab.Results.Suite | Should -Not -Contain 'HyperV'
        $Lab.Results.Command | Should -Contain 'Backup-GroupPolicy'
        ($Lab.Plan.Tools | Where-Object Command -EQ 'Get-ServerTriage').Status | Should -Be 'Incomplete'
        ($Lab.Plan.Tools | Where-Object Command -EQ 'Get-VirtualDiskHealth').Status | Should -Be 'NotRun'
        $scripts = @($fake.Requests.properties.source.script | Where-Object { $_ -match "phase = '(InstallHyperV|HyperVReady)'" })
        $scripts.Count | Should -Be 2
        foreach ($scriptText in $scripts) { $scriptText | Should -Match "machine = 'SRV01'" }
    }

    It 'cleans up after a lost deployment response and refuses deletion if ownership tags change' {
        $fake.FailDeployment = $true
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*Synthetic deployment failure*'
        $Lab.Cleanup | Should -Be 'Deleted'
        $fake.Operations.Clear()
        $fake.Exists = $true
        $fake.Stack.tags.toolboxLabId = '123456789abc'
        { Remove-LabStack } | Should -Throw '*tags*'
        $fake.Operations | Should -Not -Contain 'stack group delete'
    }

    It 'will not reuse an existing stack or delete across subscription boundaries' {
        $fake.Exists = $true
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*existing*'
        $fake.Group.id = '/subscriptions/other/resourceGroups/ryroeu'
        { Remove-LabStack } | Should -Throw '*resource group*'
        $fake.Operations | Should -Not -Contain 'stack group create'
        $fake.Operations | Should -Not -Contain 'stack group delete'
    }

    It 'refuses a different subscription even when a group has the same name' {
        $fake.Account.name = 'other'
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*ryroeu subscription*'
        { Remove-LabStack } | Should -Throw '*ryroeu subscription*'
        $fake.Operations | Sort-Object -Unique | Should -Be 'account show'
    }

    It 'stops before deployment if the target subscription lacks six free family vCPUs' {
        $fake.FamilyLimit = 7
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*standardDav6Family*'
        $fake.Operations | Should -Not -Contain 'stack group create'
        $fake.Operations | Should -Not -Contain 'stack group delete'
    }

    It 'requires quota for the nested host only for the partial plan' {
        $fake.HostLimit = 1
        $Lab.Plan = Get-LabPlan -Partial
        $Lab.Suites = $Lab.Plan.Suites
        { Invoke-LabRun -Lab $Lab } | Should -Throw '*standardEBSv5Family*'
        $fake.Operations | Should -Not -Contain 'stack group create'
    }

    It 'only allows the exact test image disk on a stack tagged for partial tests' {
        $disk = @{ id = "$resourceBase/providers/Microsoft.Compute/disks/$($Lab.Stack)-offline"; status = 'managed' }
        $fake.Stack.properties.resources += $disk
        { Assert-LabStack } | Should -Throw '*Unexpected resource*'
        $fake.Stack.tags.labMode = 'partial'
        Assert-LabStack | Should -Be 'Succeeded'
        $disk.id += '-other'
        { Assert-LabStack } | Should -Throw '*Unexpected resource*'
    }

    It 'does not delete a stack that contains an unrelated resource or a resource outside ryroeu' {
        $fake.Exists = $true
        $fake.Stack.properties.resources[0].id = "$($fake.Group.id)/providers/Microsoft.Compute/virtualMachines/other"
        { Remove-LabStack } | Should -Throw '*Unexpected resource*'
        $fake.Stack.properties.resources[0].id = "/subscriptions/$subscription/resourceGroups/other/providers/Microsoft.Compute/virtualMachines/$($Lab.Stack)-DC01"
        { Remove-LabStack } | Should -Throw '*Unexpected resource*'
        $fake.Operations | Should -Not -Contain 'stack group delete'
    }

    It 'refuses a command or restart on a VM the deployment stack no longer manages' {
        $fake.Stack.properties.resources[0].status = 'deleted'
        { Invoke-LabRemote -Machine DC01 -Step Prepare -Script 'throw' } | Should -Throw '*does not own DC01*'
        { Restart-LabMachine -Machine DC01 } | Should -Throw '*does not own DC01*'
        $fake.Requests.Count | Should -Be 0
        $fake.Operations | Should -Not -Contain 'vm restart'
    }

    It 'reports failed cleanup if a resource survives stack deletion' {
        $fake.Leftover = $true
        $fake.Exists = $true
        { Remove-LabStack } | Should -Throw '*not verified*'
        $fake.Operations | Should -Not -Contain 'group delete'
    }
}
