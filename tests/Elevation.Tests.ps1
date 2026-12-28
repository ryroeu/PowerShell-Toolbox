BeforeAll {
    . (Join-Path $PSScriptRoot .. AdminToolbox.ps1)
}

Describe 'Elevation from a standard terminal' {
    BeforeEach {
        Mock Test-ToolboxAdministrator { $false }
    }

    It 'keeps supported administrator tools selectable and distinguishes ordinary reads' {
        $tools = Get-ToolboxTool
        Mock Test-ToolboxAdministrator { $true }
        $asAdmin = Get-ToolboxTool
        $adminCommands = ($script:ToolboxCatalog | Where-Object Admin).Command
        foreach ($entry in $asAdmin | Where-Object { -not $_.Unavailable -and $_.Command -in $adminCommands }) {
            $tool = $tools | Where-Object Command -EQ $entry.Command
            $tool.Unavailable | Should -BeNullOrEmpty -Because $entry.Command
            $tool.NeedsElevation | Should -BeTrue -Because $entry.Command
            $entry.NeedsElevation | Should -BeFalse -Because $entry.Command
        }
        ($tools | Where-Object Command -EQ Get-TimeSource).NeedsElevation | Should -BeFalse
    }

    It 'still blocks unsupported platforms and missing modules' {
        $catalog = $script:ToolboxCatalog
        try {
            $script:ToolboxCatalog = @(
                @{ Command = 'Set-TimeSource'; Admin = $true; Platform = 'UnsupportedOS' }
                @{ Command = 'Sync-ComputerTime'; Admin = $true; Platform = 'Windows', 'Linux', 'MacOS'; Module = 'Toolbox.Missing.TestModule' }
            )
            $tools = Get-ToolboxTool
            ($tools | Where-Object Command -EQ Set-TimeSource).Unavailable | Should -Match 'UnsupportedOS'
            ($tools | Where-Object Command -EQ Sync-ComputerTime).Unavailable | Should -Match 'Toolbox.Missing.TestModule'
        } finally { $script:ToolboxCatalog = $catalog }
    }

    It 'routes each administrator function through elevation even when called directly' {
        $missing = foreach ($entry in $script:ToolboxCatalog | Where-Object Admin) {
            $body = (Get-Command $entry.Command -CommandType Function).ScriptBlock.Ast.Body
            $call = $body.Find({
                param($node)
                $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Invoke-ToolboxElevated'
            }, $false)
            if (-not $call) { $entry.Command }
        }
        $missing | Should -BeNullOrEmpty
    }

    It 'confirms custom time servers before elevation and allows a retry after denial' {
        Mock Write-ToolboxHeader {}
        Mock Write-ToolboxAudit {}
        Mock Write-Host {}
        Mock Show-ToolboxResult {}
        Mock Set-WindowsTimeSource { throw 'Unexpected local change' }
        Mock Set-LinuxTimeSource { throw 'Unexpected local change' }
        Mock Set-MacTimeSource { throw 'Unexpected local change' }
        Mock Invoke-ToolboxElevated { throw 'Administrator access denied' }
        $script:answers = [Collections.Generic.Queue[string]]::new()
        Mock Read-ToolboxLine { $script:answers.Dequeue() }
        $tool = Get-ToolboxTool | Where-Object Command -EQ Set-TimeSource
        foreach ($confirm in 'n', 'y', 'y') {
            $script:answers.Enqueue('Custom')
            $script:answers.Enqueue('clock.example.org')
            if ($IsWindows) { $script:answers.Enqueue('n') }
            $script:answers.Enqueue($confirm)
            $script:answers.Enqueue('')
        }

        Invoke-ToolboxMenuTool $tool
        Should -Invoke Invoke-ToolboxElevated -Times 0
        Invoke-ToolboxMenuTool $tool
        Should -Invoke Invoke-ToolboxElevated -Exactly -Times 1 -ParameterFilter {
            $Command -eq 'Set-TimeSource' -and $Argument.Location -eq 'Custom' -and $Argument.TimeServer[0] -eq 'clock.example.org'
        }
        Should -Invoke Write-Host -ParameterFilter { $Object -like '*Administrator access denied*' }
        Should -Invoke Show-ToolboxResult -Times 0
        Mock Invoke-ToolboxElevated { 'Success' }
        Invoke-ToolboxMenuTool $tool
        Should -Invoke Show-ToolboxResult -Exactly -Times 1 -ParameterFilter { $InputObject[0] -eq 'Success' }
        $script:answers.Count | Should -Be 0
    }

    It 'elevates <ToolName> only for AllUsers' -ForEach @(
        @{ ToolName = 'Install-GalleryModule'; Result = 'Already installed' }
        @{ ToolName = 'Remove-OldModuleVersion'; Result = 'Removed' }
    ) {
        Mock Invoke-ToolboxElevated { 'Elevated' }
        function Get-InstalledPSResource {
            param($Name, $Scope)
            if ($Scope -ne 'CurrentUser') { throw 'Unexpected local module lookup' }
            foreach ($version in '2.0', '1.0') { [pscustomobject]@{ Name = $Name; Version = [version]$version } }
        }
        function Uninstall-PSResource {}
        function Install-PSResource { throw 'Unexpected module installation' }

        (& $ToolName -Name Fixture -Scope CurrentUser).Result | Should -Be $Result
        Should -Invoke Invoke-ToolboxElevated -Times 0
        & $ToolName -Name Fixture -Scope AllUsers | Should -Be 'Elevated'
        Should -Invoke Invoke-ToolboxElevated -Exactly -Times 1 -ParameterFilter {
            $Command -eq $ToolName -and $Argument.Scope -eq 'AllUsers' -and $Argument.Name -contains 'Fixture'
        }
    }
}

Describe 'Single-command administrator worker' {
    It 'rejects arbitrary commands, ordinary reads, unknown parameters and personal scopes' {
        foreach ($name in 'Get-TimeSource', 'Invoke-Expression', 'Set-TimeSource; whoami', '*') {
            { Get-ToolboxElevationTarget $name } | Should -Throw '*catalog*'
        }
        $tool = Get-ToolboxElevationTarget Clear-DnsCache
        $data = ConvertTo-ToolboxRequest $tool @{} | ConvertFrom-Json -AsHashtable
        $data.ErrorAction = @('Ignore')
        { ConvertFrom-ToolboxRequest $tool ($data | ConvertTo-Json -Compress) } | Should -Throw '*fields*'
        { Assert-ToolboxElevationScope Install-GalleryModule @{ Scope = 'CurrentUser' } } | Should -Throw '*scope*'
        { Assert-ToolboxElevationScope Import-CertificateFile @{ Store = 'Cert:\CurrentUser\My' } } | Should -Throw '*scope*'
        { Assert-ToolboxElevationScope Add-ModuleFolder @{ Target = 'User' } } | Should -Throw '*scope*'
    }

    It 'will not run a worker without actual administrator rights' {
        Mock Test-ToolboxAdministrator { $false }
        Mock Invoke-ToolboxWorkerCommand { throw 'Worker must never run' }
        { Invoke-ToolboxElevationWorker -Command Sync-ComputerTime } | Should -Throw '*did not receive administrator access*'
        Should -Invoke Invoke-ToolboxWorkerCommand -Times 0
    }

    It 'transfers only declared fields, preserving arrays, switches and credential types' {
        function Test-Transfer {
            param([string[]]$Names, [switch]$Flag, [securestring]$Secret, [pscredential]$Credential, [ipaddress[]]$Servers)
            [pscustomobject]@{ Names = $Names; Flag = [bool]$Flag; Secret = $Secret; Credential = $Credential; Servers = $Servers }
        }
        $tool = Get-Command Test-Transfer
        $secret = [Net.NetworkCredential]::new('', 'fixture').SecurePassword
        $values = [ordered]@{
            Names = @("quoted 'value' `n caf`u{e9}", '2022-01-01T00:00:00Z'); Flag = [switch]::new($false)
            Secret = $secret; Credential = [pscredential]::new('example\user', $secret)
            Servers = [ipaddress[]]@('::1'); ErrorAction = 'Stop'
        }
        $request = ConvertTo-ToolboxRequest $tool $values
        $restored = (ConvertFrom-ToolboxRequest $tool $request).Argument
        $restored.Count | Should -Be 5
        $result = Test-Transfer @restored
        $result.Names | Should -BeExactly $values.Names
        $result.Flag | Should -BeFalse
        $result.Servers.Count | Should -Be 1
        $result.Servers[0].ToString() | Should -Be '::1'
        $result.Secret | Should -BeOfType securestring
        $result.Credential | Should -BeOfType pscredential
        $result.Credential.UserName | Should -BeExactly 'example\user'
        $result.Credential.GetNetworkCredential().Password | Should -BeExactly 'fixture'
    }

    It 'keeps output, warnings and failures separate without running an operating system command' {
        function Get-WorkerFixture {
            [CmdletBinding()]
            param([string]$Name)
            Write-Warning 'warning from worker'
            [pscustomobject]@{ Name = $Name; Date = [datetime]::Today }
            throw 'failure after output'
        }
        $tool = Get-Command Get-WorkerFixture
        $message = "line 1`nline 2 `u{65e5}`u{672c}`u{8a9e}"
        $request = ConvertTo-ToolboxRequest $tool @{ Name = $message }
        $source = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes("$request`n"))
        $reply = [IO.MemoryStream]::new()
        $sink = [IO.MemoryStream]::new()
        try {
            Invoke-ToolboxWorkerCommand $tool $source $reply
            $reply.Position = 0
            $rows = [Collections.Generic.List[object]]::new()
            $failure = $null
            try { Invoke-ToolboxExchange $reply $sink $request 3>&1 | ForEach-Object { $rows.Add($_) } }
            catch { $failure = $_.Exception.Message }
            $failure | Should -Be 'failure after output'
            $rows.Count | Should -Be 2
            $rows[0].Message | Should -Be 'warning from worker'
            $rows[1].Name | Should -BeExactly $message
            $rows[1].Date | Should -BeOfType datetime
        }
        finally { $source.Dispose(); $reply.Dispose(); $sink.Dispose() }
    }

    It 'does not report success when authentication or the worker ends early' {
        foreach ($message in '', "Ready`n") {
            $source = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($message))
            $sink = [IO.MemoryStream]::new()
            try {
                { Invoke-ToolboxExchange $source $sink '{}' } | Should -Throw
                if (-not $message) { $sink.Length | Should -Be 0 }
            }
            finally { $source.Dispose(); $sink.Dispose() }
        }
    }
}
