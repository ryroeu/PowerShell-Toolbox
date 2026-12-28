[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares setup variables across test blocks.')]
param()

Describe 'Local Windows capabilities' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')

        enum CapabilityTestState { NotPresent = 0; Installed = 4 }

        # Keep the entire DISM interaction local to this fixture, including on Windows.
        function Import-DismModule {}
        function Get-WindowsCapability {
            [CmdletBinding()]
            param([switch]$Online, [string]$Name = '*')
            if (-not $Online) { throw 'Expected the running system.' }
            foreach ($key in $dismInventory.Keys) {
                if ($key -like $Name) { [pscustomobject]@{ Name = $key; State = $dismInventory[$key] } }
            }
        }
        function Add-WindowsCapability {
            [CmdletBinding()]
            param([switch]$Online, [string]$Name)
            $dismChanges.Add("add $Name")
            if (-not $Online) { throw 'Expected the running system.' }
            $dismInventory[$Name] = 'Installed'
            [pscustomobject]@{ RestartNeeded = $true }
        }
        function Remove-WindowsCapability {
            [CmdletBinding()]
            param([switch]$Online, [string]$Name)
            $dismChanges.Add("remove $Name")
            if (-not $Online) { throw 'Expected the running system.' }
            $dismInventory[$Name] = 'NotPresent'
            [pscustomobject]@{ RestartNeeded = $false }
        }
    }

    BeforeEach {
        Mock Test-ToolboxAdministrator { $true }
        $dns = 'Rsat.Dns.Tools~~~~0.0.1.0'
        $dhcp = 'Rsat.DHCP.Tools~~~~0.0.1.0'
        $ssh = 'OpenSSH.Client~~~~0.0.1.0'
        $dismInventory = [ordered]@{ $dns = 'NotPresent'; $dhcp = 'Installed'; $ssh = 'Installed' }
        $dismChanges = [Collections.Generic.List[string]]::new()
    }

    It 'finds all three tools and validates exact names before confirmation' {
        $tools = Find-ToolboxTool -Tool (Get-ToolboxTool) -Text 'Windows capabilities' |
            Where-Object Command -Like '*-LocalWindowsCapability'
        $tools.Command | Should -Be @('Add-LocalWindowsCapability', 'Remove-LocalWindowsCapability', 'Get-LocalWindowsCapability')
        $tools.Risk | Should -Be @('Change', 'Disruptive', 'Read')
        foreach ($command in 'Add-LocalWindowsCapability', 'Remove-LocalWindowsCapability') {
            $field = Get-ToolboxParameter $command | Where-Object Name -EQ Name
            $field.Mandatory | Should -BeTrue
            (ConvertTo-ToolboxValue $field "$dns, $ssh") | Should -Be @($dns, $ssh)
            { ConvertTo-ToolboxValue $field 'Rsat.*' } | Should -Throw '*without wildcards*'
        }
    }

    It 'lists full names in order and combines a wildcard with the installed filter' {
        (Get-LocalWindowsCapability).Name | Should -Be @($ssh, $dhcp, $dns)
        (Get-LocalWindowsCapability -Name 'Rsat.*').State | Should -Be @('Installed', 'NotPresent')
        (Get-LocalWindowsCapability -Name 'Rsat.*' -InstalledOnly).Name | Should -Be $dhcp
        $dismChanges.Count | Should -Be 0
    }

    It 'installs only missing capabilities and reports restart needs per item' {
        $rows = @(Add-LocalWindowsCapability -Name $dns.ToUpperInvariant(), $ssh, $dns)
        $dismChanges | Should -Be @("add $dns")
        $rows.Name | Should -Be @($dns, $ssh)
        $rows.State | Should -Be @('Installed', 'Installed')
        $rows.Changed | Should -Be @($true, $false)
        $rows.RestartNeeded | Should -Be @($true, $false)
    }

    It 'keeps state labels from the Windows PowerShell compatibility session' {
        $xml = [Management.Automation.PSSerializer]::Serialize([CapabilityTestState]::Installed)
        $dismInventory[$dhcp] = [Management.Automation.PSSerializer]::Deserialize($xml)
        (Get-LocalWindowsCapability -Name 'Rsat.*' -InstalledOnly).State | Should -Be 'Installed'
        (Add-LocalWindowsCapability -Name $dhcp).Changed | Should -BeFalse
        $dismChanges.Count | Should -Be 0
    }

    It 'removes only installed capabilities and reports the resulting states' {
        $rows = @(Remove-LocalWindowsCapability -Name $dns, $ssh)
        $dismChanges | Should -Be @("remove $ssh")
        $rows.Name | Should -Be @($dns, $ssh)
        $rows.State | Should -Be @('NotPresent', 'NotPresent')
        $rows.Changed | Should -Be @($false, $true)
        $rows.RestartNeeded | Should -Be @($false, $false)
    }

    It 'rejects <_> before changing any capability in the batch' -ForEach @('Rsat.*', 'Missing.Tools~~~~0.0.1.0') {
        $invalid = $_
        { Add-LocalWindowsCapability -Name $dns, $invalid } | Should -Throw
        { Remove-LocalWindowsCapability -Name $ssh, $invalid } | Should -Throw
        $dismChanges.Count | Should -Be 0
    }
}
