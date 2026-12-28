BeforeAll {
    . "$PSScriptRoot/../AdminToolbox.ps1"
    $ConfirmPreference = 'None'
}

Describe 'Per-computer results' {
    It 'keeps rows emitted before a local failure with array properties intact' {
        $rows = @(Invoke-OnComputer -ErrorAction SilentlyContinue -ErrorVariable problems -ScriptBlock {
                [pscustomobject]@{ Services = @('One'); Errors = @() }
                throw 'Second action failed'
            })
        $rows.Count | Should -Be 1
        $rows[0].ComputerName | Should -Be ([Environment]::MachineName)
        $rows[0].Services.GetType().IsArray | Should -BeTrue
        $rows[0].Errors.Count | Should -Be 0
        "$problems" | Should -Match 'Second action failed'
    }

    It 'keeps remote partial results and continues with the next computer' {
        function Invoke-Command {
            param($ComputerName)
            [pscustomobject]@{ PSComputerName = 'ignored'; Result = 'Done' }
            if ($ComputerName -eq 'host-one') { throw 'Disconnected' }
        }
        $rows = @(Invoke-OnComputer -ComputerName host-one, host-two -ScriptBlock {} -ErrorAction SilentlyContinue -ErrorVariable problems)
        $rows.ComputerName | Should -Be @('host-one', 'host-two')
        $rows[0].PSObject.Properties.Name | Should -Not -Contain 'PSComputerName'
        "$problems" | Should -Match 'host-one.*Disconnected'
    }
}

Describe 'Disk space alerts' {
    BeforeEach {
        $alerts = [Collections.Generic.List[string]]::new()
        $mail = @{ SmtpServer = 'unused.invalid'; From = 'sender@example.org'; To = 'recipient@example.org' }
        function Send-SmtpMessage { param($Body) $alerts.Add($Body) }
        function Invoke-Command { throw 'Host unavailable' }
    }

    It 'does not claim every drive is healthy when any target fails' {
        function Get-CimInstance { [pscustomobject]@{ DeviceID = 'C:'; Size = 10000; FreeSpace = 2000 } }
        { Send-DiskSpaceAlert @mail -MonitorComputer '.', 'unavailable' -ErrorAction SilentlyContinue } | Should -Throw '*incomplete*'
        $alerts.Count | Should -Be 0
    }

    It 'reports a missing drive inventory' {
        function Get-CimInstance {}
        { Send-DiskSpaceAlert @mail -ErrorAction SilentlyContinue } | Should -Throw '*incomplete*'
        $alerts.Count | Should -Be 0
    }

    It 'still alerts at 9.96 percent with a 10 percent threshold when a second target fails' {
        function Get-CimInstance { [pscustomobject]@{ DeviceID = 'C:'; Size = 10000; FreeSpace = 996 } }
        $low = Send-DiskSpaceAlert @mail -MonitorComputer '.', 'unavailable' -ErrorAction SilentlyContinue
        $low.Low | Should -BeTrue
        $low.FreePercent | Should -Be 9.96
        $alerts.Count | Should -Be 1
        $alerts[0] | Should -Match 'could not be checked'
    }

    It 'allows an all-clear at exactly the threshold after a successful check' {
        function Get-CimInstance { [pscustomobject]@{ DeviceID = 'C:'; Size = 10000; FreeSpace = 1000 } }
        Send-DiskSpaceAlert @mail | Should -Match 'Every drive'
        $alerts.Count | Should -Be 0
    }
}

Describe 'Windows static IP validation' {
    BeforeEach {
        $settings = @{ InterfaceAlias = 'Test'; IPAddress = '192.0.2.3'; PrefixLength = 24; DefaultGateway = '192.0.2.1'; DnsServerAddress = '192.0.2.2' }
        $changes = [Collections.Generic.List[string]]::new()
        function Get-NetAdapter { [pscustomobject]@{ ifIndex = 42; Status = 'Up' } }
        function Get-NetIPInterface { [pscustomobject]@{ Dhcp = 'Disabled' } }
        function Get-WindowsStaticAddress { @{ Addresses = @([pscustomobject]@{ IPAddress = '192.0.2.10'; PrefixLength = 24 }); Gateways = @() } }
        function Remove-WindowsStaticAddress { $changes.Add('remove') }
        function New-NetIPAddress { param($IPAddress) $changes.Add("$IPAddress") }
        function Set-DnsClientServerAddress { $changes.Add('dns') }
        function Start-Sleep {}
    }

    It 'restores the original IP before touching DNS for <_>' -ForEach @('Invalid', 'Deprecated', 'Duplicate') {
        $addressState = $_
        function Get-NetIPAddress { [pscustomobject]@{ AddressState = $addressState } }
        { Set-WindowsStaticAddress @settings } | Should -Throw '*old settings were put back*'
        $changes | Should -Be @('remove', '192.0.2.3', 'remove', '192.0.2.10')
    }

    It 'waits for the new address to become preferred before changing DNS' {
        $states = [Collections.Generic.Queue[string]]::new([string[]]@('Tentative', 'Preferred'))
        function Get-NetIPAddress { [pscustomobject]@{ AddressState = $states.Dequeue() } }
        Set-WindowsStaticAddress @settings
        $states.Count | Should -Be 0
        $changes | Should -Be @('remove', '192.0.2.3', 'dns')
    }
}

Describe 'Remote copy' {
    BeforeEach {
        $copy = @{ ComputerName = 'host-one'; SourcePath = "$PSScriptRoot/../README.md"; DestinationFolder = 'Z:\target' }
        $copies = [Collections.Generic.List[string]]::new()
        function New-PSDrive {}
        function Remove-PSDrive {}
        function New-Item { throw 'The target already exists' }
        function Copy-Item { param($Destination) $copies.Add($Destination) }
    }

    It 'rejects a file where a destination folder is required' {
        function Test-Path { param($PathType) $PathType -ne 'Container' }
        $result = Copy-FileToComputer @copy
        $result.Copied | Should -BeFalse
        $result.Error | Should -Match 'not a folder'
        $result.Path | Should -BeNullOrEmpty
        $copies.Count | Should -Be 0
    }

    It 'copies into a folder on a remote drive even when the drive does not exist locally' {
        function Test-Path { $true }
        $result = Copy-FileToComputer @copy
        $result.Copied | Should -BeTrue
        $result.Path | Should -Be 'Z:\target\README.md'
        $copies.Count | Should -Be 1
    }
}

Describe 'Module installation scope' {
    It 'ignores a newer module installed only for the current user' {
        Mock Test-ToolboxAdministrator { $true }
        $scopes = [Collections.Generic.List[string]]::new()
        function Get-InstalledPSResource {
            param($Scope)
            if ($Scope -ne 'AllUsers') { [pscustomobject]@{ Version = [version]'3.0' } }
            elseif ($scopes.Count) { [pscustomobject]@{ Version = [version]'2.0' } }
        }
        function Install-PSResource { param($Scope) $scopes.Add($Scope) }
        function Update-PSResource { throw 'Unexpected update' }
        $result = Install-GalleryModule -Name 'Example' -Scope AllUsers
        $scopes | Should -Be @('AllUsers')
        $result.Result | Should -Be 'Installed'
        $result.Version | Should -Be '2.0'
    }
}

Describe 'CredSSP policy' {
    It 'maps supported names case-insensitively without accessing the registry' {
        Get-CredSspProtectionValue strict | Should -Be 0
        Get-CredSspProtectionValue MITIGATED | Should -Be 1
        Get-CredSspProtectionValue Vulnerable | Should -Be 2
    }
}

Describe 'CSV comparison' {
    It 'reads the <_> column on each row instead of a property of the array' -ForEach @('Count', 'Length') {
        $column = $_
        $paths = @{
            FirstPath  = Join-Path $TestDrive 'first.csv'
            SecondPath = Join-Path $TestDrive 'second.csv'
            KeyColumn  = $column
        }
        Set-Content -LiteralPath $paths.FirstPath -Value $column, '21', '1'
        Set-Content -LiteralPath $paths.SecondPath -Value $column, '21'
        (Compare-CsvFile @paths -Show InBoth).$column | Should -Be '21'
        (Compare-CsvFile @paths -Show Missing).$column | Should -Be '1'
    }
}
