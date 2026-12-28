[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares setup variables across test blocks.')]
param()

Describe 'Windows Server module discovery and Repadmin' {
    BeforeAll {
        # Only the functions under test enter the runspace. No Windows modules or native tools are loaded.
        $path = Join-Path $PSScriptRoot .. AdminToolbox.ps1
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
        if ($errors) { throw $errors[0] }
        $names = 'Get-WindowsComponent', 'Add-WindowsComponent', 'Remove-WindowsComponent', 'Add-ServerManagementTool', 'Get-ReplicationDetail'
        $functions = $ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in $names
        }, $true)
        if ($functions.Count -ne $names.Count) { throw 'Expected five server functions in the toolbox.' }
        $source = $functions.Extent.Text -join [Environment]::NewLine

        $stubs = @{
            'Test-ToolboxAdministrator' = { $true }
            'Get-Module' = {
                param([string]$Name, [switch]$ListAvailable, [switch]$SkipEditionCheck)
                if ($Name -ne 'ServerManager' -or -not $ListAvailable -or -not $SkipEditionCheck) {
                    throw 'ServerManager is visible only with -ListAvailable -SkipEditionCheck.'
                }
                $state.Discoveries++
                [pscustomobject]@{ Name = $Name }
            }
            'Import-DismModule' = { throw 'Unexpected client DISM fallback.' }
            'Get-WindowsFeature' = {
                [CmdletBinding()]
                param([string]$Name)
                $state.Calls.Add("list $Name")
                [pscustomobject]@{ Name = 'Web-Server'; InstallState = 'Installed'; DisplayName = 'Web Server' }
                [pscustomobject]@{ Name = 'Web-Asp-Net'; InstallState = 'Available'; DisplayName = 'ASP.NET' }
            }
            'Install-WindowsFeature' = {
                [CmdletBinding()]
                param([string[]]$Name, [switch]$IncludeManagementTools, [switch]$IncludeAllSubFeature)
                $state.Calls.Add("install $Name management=$IncludeManagementTools children=$IncludeAllSubFeature")
                @{ Success = $true; RestartNeeded = 'No' }
            }
            'Uninstall-WindowsFeature' = {
                [CmdletBinding()]
                param([string[]]$Name, [switch]$Remove)
                $state.Calls.Add("uninstall $Name files=$Remove")
                @{ Success = $true; RestartNeeded = 'Yes' }
            }
            'Test-Path' = {
                param([string]$LiteralPath)
                $LiteralPath -eq "$env:SystemRoot\System32\repadmin.exe"
            }
            'Invoke-NativeTool' = {
                param([string]$FileName, [string[]]$ArgumentList)
                $state.Calls.Add("$FileName $($ArgumentList -join ' ')")
                $code = $state.ExitCodes[$state.Calls.Count - 1]
                if ($null -eq $code) { throw 'Unexpected native invocation.' }
                # Set the exit status only in the calling toolbox function inside this test's runspace.
                Set-Variable -Scope 1 -Name LASTEXITCODE -Value $code
                if ($code -ne 0) { throw "Simulated native failure $code" }
                if ($ArgumentList[-1] -eq '/csv') { 'CSV report' } else { 'Text report' }
            }
        }

        function Invoke-ServerFixture {
            param([string]$Operation, [hashtable]$Options)
            $session = [Management.Automation.Runspaces.InitialSessionState]::Create()
            $session.LanguageMode = 'FullLanguage'
            foreach ($name in 'Select-Object', 'Where-Object', 'Set-Variable') {
                $type = (Get-Command -Name $name -CommandType Cmdlet).ImplementingType
                $session.Commands.Add([Management.Automation.Runspaces.SessionStateCmdletEntry]::new($name, $type, $null))
            }
            foreach ($stub in $stubs.GetEnumerator()) {
                $session.Commands.Add([Management.Automation.Runspaces.SessionStateFunctionEntry]::new($stub.Key, $stub.Value.ToString()))
            }
            $engine = [powershell]::Create($session)
            try {
                $script = 'param($state, $operation, $options)
                    $ErrorActionPreference = "Stop"
                    $PSModuleAutoLoadingPreference = "None"
                ' + $source + [Environment]::NewLine + '& $operation @options'
                $null = $engine.AddScript($script).AddArgument($state).AddArgument($Operation).AddArgument($Options)
                $engine.Invoke()
            }
            finally { $engine.Dispose() }
        }
    }

    BeforeEach {
        $state = @{ Calls = [Collections.Generic.List[string]]::new(); Discoveries = 0; ExitCodes = @(0) }
    }

    Context 'ServerManager available only when edition checks are skipped' {
        AfterEach { $state.Discoveries | Should -Be 1 }

        It 'lists installed server features' {
            $result = @(Invoke-ServerFixture Get-WindowsComponent @{ Name = 'Web-*'; InstalledOnly = $true })
            $result.Count | Should -Be 1
            $result[0].Name | Should -Be 'Web-Server'
            $result[0].State | Should -Be 'Installed'
            $state.Calls | Should -Be 'list Web-*'
        }

        It 'installs a role with management tools and requested subfeatures' {
            $result = Invoke-ServerFixture Add-WindowsComponent @{ Name = 'Web-Server'; IncludeSubFeature = $true }
            $result.Success | Should -BeTrue
            $result.RestartNeeded | Should -Be 'No'
            $state.Calls | Should -Be 'install Web-Server management=True children=True'
        }

        It 'removes a role with the requested payload option' {
            $result = Invoke-ServerFixture Remove-WindowsComponent @{ Name = 'Web-Server'; RemoveFiles = $true }
            $result.Feature | Should -Be 'Web-Server'
            $result.RestartNeeded | Should -Be 'Yes'
            $state.Calls | Should -Be 'uninstall Web-Server files=True'
        }

        It 'maps management tools to the server RSAT role names' {
            $result = @(Invoke-ServerFixture Add-ServerManagementTool @{ Tool = 'ActiveDirectory', 'DNS' })
            $result.Tool | Should -Be @('ActiveDirectory', 'DNS')
            $result.State | Should -Be @('Installed', 'Installed')
            $state.Calls | Should -Be @('install RSAT-AD-Tools management=False children=True', 'install RSAT-DNS-Server management=False children=True')
        }
    }

    Context 'Replication detail reports' {
        It 'keeps a successful Partners text report without retrying' {
            Invoke-ServerFixture Get-ReplicationDetail @{ Report = 'Partners'; DomainController = 'dc.example.invalid' } | Should -Be 'Text report'
            $state.Calls | Should -Be 'repadmin.exe /showrepl dc.example.invalid'
        }

        It 'retries Partners error 234 once as CSV on the original controller' {
            $state.ExitCodes = 234, 0
            Invoke-ServerFixture Get-ReplicationDetail @{ Report = 'Partners'; DomainController = 'dc.example.invalid' } | Should -Be 'CSV report'
            $state.Calls | Should -Be @('repadmin.exe /showrepl dc.example.invalid', 'repadmin.exe /showrepl dc.example.invalid /csv')
        }

        It 'propagates error 234 from <_> without retrying' -ForEach 'Summary', 'Queue', 'LastBackup', 'Latency' {
            $state.ExitCodes = 234, 0
            $report = $_
            { Invoke-ServerFixture Get-ReplicationDetail @{ Report = $report } } | Should -Throw '*Simulated native failure 234*'
            $state.Calls.Count | Should -Be 1
        }

        It 'propagates other Partners errors without retrying' {
            $state.ExitCodes = 5, 0
            { Invoke-ServerFixture Get-ReplicationDetail @{ Report = 'Partners' } } | Should -Throw '*Simulated native failure 5*'
            $state.Calls.Count | Should -Be 1
        }

        It 'propagates CSV failure <_> without another attempt' -ForEach 5, 234 {
            $state.ExitCodes = 234, $_, 0
            { Invoke-ServerFixture Get-ReplicationDetail @{ Report = 'Partners' } } | Should -Throw "*Simulated native failure $_*"
            $state.Calls | Should -Be @('repadmin.exe /showrepl *', 'repadmin.exe /showrepl * /csv')
        }
    }
}
