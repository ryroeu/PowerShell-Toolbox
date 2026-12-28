[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'The test-scoped CIM stub keeps the Windows checks offline on every platform.')]
param()

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
}

Describe 'Server triage' {
    BeforeAll {
        function Get-DiskSpaceReport {
            param($ComputerName, $WarningPercent)
            if ($ComputerName -eq 'offline') { throw 'unreachable' }
            [pscustomobject]@{ Drive = 'C:'; FreePercent = 12; FreeGB = 6; Low = 12 -lt $WarningPercent }
        }
        function Get-EventLogSummary {
            param($ComputerName, $LogName, $Hours, [switch]$ErrorsOnly)
            if ($ComputerName -eq 'offline' -or $LogName -eq 'DNS Server') { throw 'access denied' }
            if ($LogName -eq 'System' -and $Hours -eq 6 -and $ErrorsOnly) {
                [pscustomobject]@{ Log = 'System'; Level = 'Critical'; Count = 5; Source = 'Test'; Id = 42; Message = 'test event' }
            }
            if ($LogName -eq 'Directory Service') { [pscustomobject]@{ Log = $LogName; Level = $null; Count = 1; Id = 10 } }
        }
    }

    It 'preserves each server, low disks and event counts despite failures in other checks' {
        $rows = @(Get-ServerTriage -ComputerName offline,dc -ServerRole DomainController -Hours 6 -WarningPercent 15)
        $rows.Count | Should -Be 12
        $rows.Where({ $_.ComputerName -eq 'offline' -and $_.Status -eq 'Unknown' }).Count | Should -Be 6
        $dc = $rows.Where({ $_.ComputerName -eq 'dc' })
        ($dc | Where-Object Check -EQ 'DNS Server').Status | Should -Be 'Unknown'
        ($dc | Where-Object Check -EQ 'DNS Server').Count | Should -BeNullOrEmpty
        ($dc | Where-Object Check -EQ 'Directory Service').Status | Should -Be 'Critical or error'
        ($dc | Where-Object Check -EQ 'C:').Status | Should -Be 'Low space'
        ($dc | Where-Object Check -EQ 'Application').Status | Should -Be 'OK'
        ($dc | Where-Object Check -EQ 'Application').Count | Should -Be 0
        ($dc | Where-Object Check -EQ 'System').Count | Should -Be 5
        ($dc | Where-Object Check -EQ 'System').Id | Should -Be 42
    }

    It 'adds the Hyper-V channels only for the Hyper-V profile' {
        @(Get-ServerTriage).Count | Should -Be 3
        $rows = @(Get-ServerTriage -ServerRole HyperV)
        $rows.Check | Should -Contain 'Microsoft-Windows-Hyper-V-VMMS-Admin'
        $rows.Check | Should -Contain 'Microsoft-Windows-Hyper-V-Worker-Admin'
        $rows.Status | Should -Not -Contain 'Unknown'
        $rows.ComputerName | Sort-Object -Unique | Should -Be ([Environment]::MachineName)
    }
}

Describe 'Server first-boot review' {
    BeforeAll {
        function Get-CimInstance { @{ Name = 'test'; Domain = 'WORKGROUP'; PartOfDomain = $false } }
        function Get-NetIPAddress { @{ InterfaceAlias = 'LAN'; IPAddress = '192.0.2.1'; PrefixLength = 24; PrefixOrigin = 'Dhcp' } }
        function Get-DnsServerSetting { @{ Adapter = 'LAN'; DnsServer = '192.0.2.2' } }
        function Get-WinRmListener { throw 'listener unavailable' }
        function Get-WindowsComponent {
            [pscustomobject]@{ Name = 'FS-SMB1'; State = 'Installed' }
            [pscustomobject]@{ Name = 'DNS'; State = 'Installed' }
            [pscustomobject]@{ Name = 'Hyper-V'; State = 'Available' }
        }
    }

    BeforeEach {
        Mock Test-ToolboxAdministrator { $true }
    }

    It 'separates unverified and manually reviewed settings from confirmed mismatches' {
        $rows = @(Get-ServerSetupChecklist -ExpectedName test -ExpectedDomain toolbox.test -Feature DNS,Hyper-V,Bogus -WarningAction SilentlyContinue)
        ($rows | Where-Object Check -EQ 'Computer name').Status | Should -Be 'OK'
        ($rows | Where-Object Check -EQ 'Domain').Status | Should -Be 'Action needed'
        ($rows | Where-Object Check -EQ 'WinRM listener').Status | Should -Be 'Unknown'
        ($rows | Where-Object Check -EQ 'IPv4').Current | Should -Match 'Dhcp'
        ($rows | Where-Object Check -EQ 'Time zone').Status | Should -Be 'Review'
        ($rows | Where-Object Check -EQ 'SMBv1 feature').Status | Should -Be 'Action needed'
        ($rows | Where-Object Check -EQ 'DNS').Status | Should -Be 'OK'
        ($rows | Where-Object Check -EQ 'Hyper-V').Status | Should -Be 'Action needed'
        ($rows | Where-Object Check -EQ 'Bogus').Status | Should -Be 'Unknown'
    }

    It 'never infers that SMBv1 is off or DNS is configured from missing data' {
        Mock Get-WindowsComponent { [pscustomobject]@{ Name = 'FS-SMB1'; State = 'Unknown' } }
        Mock Get-DnsServerSetting {}
        $rows = @(Get-ServerSetupChecklist -WarningAction SilentlyContinue)
        ($rows | Where-Object Check -EQ 'SMBv1 feature').Status | Should -Be 'Unknown'
        ($rows | Where-Object Check -EQ 'DNS servers').Status | Should -Be 'Unknown'
    }
}

Describe 'Optional audit logging' {
    It 'does not enable logging by default' {
        $script:ToolboxAuditFile | Should -BeNullOrEmpty
    }

    It 'logs the start and failure without copying arguments, partial results or error messages' {
        . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1') -AuditDirectory $TestDrive
        function Get-AuditFixture {
            param($InputValue)
            [pscustomobject]@{ Value = "result-private $InputValue" }
            throw 'failure-private'
        }
        Mock Read-ToolboxArgument { @{ InputValue = 'argument-private' } }
        Mock Read-ToolboxLine { '' }
        Mock Write-ToolboxHeader {}
        Mock Show-ToolboxResult {}
        Mock Write-Host {}
        Invoke-ToolboxMenuTool @{ Command = 'Get-AuditFixture'; Risk = 'Read'; Title = 'Fixture' }
        $lines = Get-Content -LiteralPath $script:ToolboxAuditFile
        ($lines -join '') | Should -Not -Match 'private'
        $records = @($lines | ConvertFrom-Json)
        $records.State | Should -Be @('Started','Failed')
        $records[0].RunId | Should -Be $records[1].RunId
        $records[1].Command | Should -Be 'Get-AuditFixture'
        $records[1].ResultCount | Should -Be 1
    }
}
