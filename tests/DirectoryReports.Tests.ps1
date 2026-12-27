[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares fixture data between setup and test blocks.')]
param()

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
}

Describe 'Inactive computer report' {
    BeforeAll {
        function Get-ADComputer {
            [CmdletBinding()]
            param($LDAPFilter, $Properties, $SearchBase, $Server, [pscredential]$Credential)
            $fixture.Query = $PSBoundParameters
            $fixture.Computers
        }

        function New-ComputerFixture {
            param([string]$Name)
            [pscustomobject]@{
                Name = $Name
                Enabled = $true
                WhenCreated = [datetime]::UtcNow.AddDays(-250)
                LastLogonDate = [datetime]::UtcNow.AddDays(-171)
                PasswordLastSet = [datetime]::UtcNow.AddDays(-107)
                primaryGroupID = 515
                servicePrincipalName = @()
                DistinguishedName = "CN=$Name,OU=Test,DC=example,DC=org"
            }
        }
    }

    BeforeEach {
        $fixture = @{ Computers = @(New-ComputerFixture 'PC1') }
    }

    It 'uses the most recent date, scopes the query and applies the default 90-day threshold' {
        $recent = New-ComputerFixture 'PC2'
        $recent.PasswordLastSet = [datetime]::UtcNow.AddDays(-85)
        $signedIn = New-ComputerFixture 'PC3'
        $signedIn.LastLogonDate = [datetime]::UtcNow.AddDays(-1)
        $fixture.Computers += $recent, $signedIn
        $result = @(Get-InactiveDirectoryComputer -SearchBase 'OU=Test,DC=example,DC=org' -Server 'dc.example.org')
        $result.Count | Should -Be 1
        $result[0].ComputerName | Should -Be 'PC1'
        $result[0].DaysInactive | Should -Be 107
        $result[0].Status | Should -Be 'Inactive'
        $fixture.Query.SearchBase | Should -Be 'OU=Test,DC=example,DC=org'
        $fixture.Query.Server | Should -Be 'dc.example.org'
        $fixture.Query.LDAPFilter | Should -Match 'lastLogonTimestamp'
        $fixture.Query.LDAPFilter | Should -Match 'pwdLastSet'
        Get-InactiveDirectoryComputer -Days 180 | Should -BeNullOrEmpty
    }

    It 'separates missing logons from known inactivity and only includes new accounts in an inventory' {
        $computer = $fixture.Computers[0]
        $computer.Enabled = $false
        $computer.LastLogonDate = $computer.PasswordLastSet = $null
        (Get-InactiveDirectoryComputer).DaysInactive | Should -Be 250
        $computer.WhenCreated = [datetime]::UtcNow
        Get-InactiveDirectoryComputer -Days 1 | Should -BeNullOrEmpty
        $result = Get-InactiveDirectoryComputer -Days 0
        $result.Enabled | Should -BeFalse
        $result.Status | Should -Be 'No logon recorded'
        $result.LastLogonDate | Should -BeNullOrEmpty
        $result.DaysInactive | Should -Be 0
        $fixture.Query.LDAPFilter | Should -Not -Match 'lastLogonTimestamp'
    }

    It 'skips both types of domain controller, cluster identities and accounts of unknown age' {
        $fixture.Computers[0].primaryGroupID = 516
        $readOnly = New-ComputerFixture 'RODC'
        $readOnly.primaryGroupID = 521
        $cluster = New-ComputerFixture 'VIRTUAL'
        $cluster.servicePrincipalName = 'HOST/virtual', 'MSClusterVirtualServer/virtual'
        $unknown = New-ComputerFixture 'UNKNOWN'
        $unknown.WhenCreated = $null
        $fixture.Computers += $readOnly, $cluster, $unknown
        Get-InactiveDirectoryComputer -WarningAction SilentlyContinue -WarningVariable skipped | Should -BeNullOrEmpty
        "$skipped" | Should -Match 'UNKNOWN'
    }
}

Describe 'Domain controller health' {
    BeforeAll {
        # Leave controller discovery and event aggregation wired to the real toolbox wrappers.
        # Their directory, DNS, socket and remoting calls are local fixtures.
        function Get-ADDomainController {
            [CmdletBinding()]
            param($Server, $Filter, [pscredential]$Credential)
            $fixture.Discovery = $PSBoundParameters
            $fixture.Controllers
        }

        function Resolve-DnsName {
            [CmdletBinding()]
            param($Name, [switch]$DnsOnly, [switch]$NoHostsFile)
            if ($Name -in $fixture.Unreachable) { throw 'Resolver unavailable' }
            if ($DnsOnly -and $NoHostsFile -and -not $fixture.EmptyDns) { [pscustomobject]@{ IPAddress = '192.0.2.1' } }
        }

        function Test-NetworkPort {
            [CmdletBinding()]
            param($Target, $Port)
            $fixture.Ports[$Target] = $Port
            foreach ($number in $Port) {
                [pscustomobject]@{ Port = $number; Reachable = $number -ne $fixture.Closed }
            }
        }

        function Get-ADReplicationPartnerMetadata {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Fixture matches the Active Directory cmdlet name.')]
            [CmdletBinding()]
            param($Partition, $Target, [pscredential]$Credential)
            $fixture.Replication = $PSBoundParameters
            if ($Target -in $fixture.Unreachable) { throw 'Replication unavailable' }
            $fixture.Partners
        }

        function Invoke-OnComputer {
            param($ComputerName, [pscredential]$Credential, $ScriptBlock, $ArgumentList)
            $fixture.Remote = $PSBoundParameters
            if ($ComputerName -in $fixture.Unreachable) { Write-Error 'Remoting denied'; return }
            if ($ArgumentList) {
                $fixture.LogQuery = $ArgumentList
                $fixture.Events
            }
            else { [pscustomobject]@{ Running = $fixture.Running; UtcTime = $fixture.Time } }
        }
    }

    BeforeEach {
        $fixture = @{
            Controllers = @(
                [pscustomobject]@{ HostName = 'dc1.example.org'; Site = 'West'; IsGlobalCatalog = $true; OperationMasterRoles = 'RIDMaster', 'PDCEmulator' }
                [pscustomobject]@{ HostName = 'dc2.example.org'; Site = 'East'; IsGlobalCatalog = $false; OperationMasterRoles = @() }
            )
            Ports = @{}
            Partners = @([pscustomobject]@{ Partner = 'partner'; LastReplicationResult = 0; LastReplicationSuccess = (Get-Date); ConsecutiveReplicationFailures = 0 })
            Running = $true
            Time = [datetime]::UtcNow
            Events = @()
        }
    }

    It 'combines healthy checks, scopes log queries and checks global catalog ports only where expected' {
        $credential = [pscredential]::new('example\operator', [securestring]::new())
        $results = @(Get-DomainControllerHealth -Server 'example.org' -Credential $credential -Hours 12)
        $results.Status | Should -Be @('OK', 'OK')
        $results[0].Roles | Should -Be 'RIDMaster, PDCEmulator'
        $fixture.Discovery.Server | Should -Be 'example.org'
        $fixture.Discovery.Credential | Should -Be $credential
        $fixture.Replication.Credential | Should -Be $credential
        $fixture.Remote.Credential | Should -Be $credential
        $fixture.Ports['dc1.example.org'] | Should -Contain 3268
        $fixture.Ports['dc2.example.org'] | Should -Not -Contain 3268
        $fixture.Ports['dc1.example.org'] | Should -Not -Contain 636
        $fixture.Replication.Partition | Should -Be '*'
        $fixture.LogQuery[0] | Should -Be @('System', 'Directory Service')
        $fixture.LogQuery[1] | Should -Be 12
        $fixture.LogQuery[2] | Should -Be @(1, 2)
    }

    It 'reports inaccessible checks as unknown and continues to the next controller' {
        $fixture.Unreachable = 'dc1.example.org'
        $results = @(Get-DomainControllerHealth)
        $results.Status | Should -Be @('Unknown', 'OK')
        $results[0].DNS | Should -Be 'Unknown'
        $results[0].Time | Should -Be 'Unknown'
        $results[0].Events | Should -Be 'Unknown'
        $results[0].Replication | Should -Be 'Unknown'
        $results[0].Details | Should -Match 'Remoting denied'
    }

    It 'distinguishes a lone controller from missing replication history in a multi-controller domain' {
        $fixture.Partners = @()
        (Get-DomainControllerHealth).Replication | Should -Be @('Unknown', 'Unknown')
        $fixture.Controllers = @($fixture.Controllers[0])
        $result = Get-DomainControllerHealth
        $result.Replication | Should -Be 'Not applicable'
        $result.Status | Should -Be 'OK'
    }

    It 'shows stale replication, clock skew and recent events as warnings' {
        $fixture.Partners[0].LastReplicationSuccess = (Get-Date).AddDays(-2)
        $fixture.Time = [datetime]::UtcNow.AddMinutes(5)
        $fixture.Events = @([pscustomobject]@{ Count = 5; Source = 'Test'; Id = 123 })
        $result = @(Get-DomainControllerHealth)[0]
        $result.Status | Should -Be 'Warning'
        $result.Replication | Should -Be 'Warning'
        $result.Time | Should -Be 'Warning'
        $result.Events | Should -Be 'Warning'
        $result.Details | Should -Match '5 critical events'
    }

    It 'prioritizes failed checks and includes actionable details' {
        $fixture.Partners[0].LastReplicationResult = 1722
        $fixture.EmptyDns = $true
        $fixture.Closed = 389
        $fixture.Running = $false
        $result = @(Get-DomainControllerHealth)[0]
        $result.Status | Should -Be 'Failed'
        $result.Replication | Should -Be 'Failed'
        $result.Time | Should -Be 'Failed'
        $result.Ports | Should -Be 'Failed'
        $result.DNS | Should -Be 'Failed'
        $result.Details | Should -Match '1722'
        $result.Details | Should -Match '389'
    }
}

Describe 'Group Policy backups' {
    BeforeAll {
        function Get-GPO {
            [CmdletBinding()]
            param([switch]$All, $Name, $Domain, $Server)
            $fixture.Lookup = $PSBoundParameters
            $fixture.Policies | Where-Object { $All -or $_.DisplayName -eq $Name }
        }

        function Backup-GPO {
            [CmdletBinding()]
            param($Guid, $Path, $Domain, $Server)
            $fixture.Calls.Add($PSBoundParameters)
            if (-not (Test-Path -LiteralPath $Path -PathType Container)) { throw 'Backup folder missing' }
            if ($Guid -eq $fixture.Denied) { throw 'Access denied' }
            if ($Guid -eq $fixture.Unconfirmed) { return }
            [pscustomobject]@{ GpoId = $Guid; Id = [guid]::NewGuid() }
        }
    }

    BeforeEach {
        $fixture = @{
            Calls = [Collections.Generic.List[object]]::new()
            Policies = @(
                [pscustomobject]@{ DisplayName = 'First'; Id = [guid]::NewGuid(); DomainName = 'example.org' }
                [pscustomobject]@{ DisplayName = 'Second'; Id = [guid]::NewGuid(); DomainName = 'example.org' }
            )
        }
    }

    It 'backs up a named policy by GUID and writes a JSON array in a fresh folder on every run' {
        $options = @{ DestinationPath = "$TestDrive/backups"; Name = 'Second'; Domain = 'example.org'; Server = 'dc1.example.org' }
        $result = Backup-GroupPolicy @options
        $again = Backup-GroupPolicy @options
        $again.Folder | Should -Not -Be $result.Folder
        $result.Folder | Should -Match 'GPO-\d{8}-\d{6}-'
        $result.Status | Should -Be 'Backed up'
        $fixture.Lookup.Name | Should -Be 'Second'
        $fixture.Calls[0].Guid | Should -Be $fixture.Policies[1].Id
        $fixture.Calls[0].Domain | Should -Be 'example.org'
        $fixture.Calls[0].Server | Should -Be 'dc1.example.org'
        $manifest = Get-Content -LiteralPath $result.Manifest -Raw | ConvertFrom-Json -NoEnumerate
        $manifest | Should -HaveCount 1
        $manifest[0].BackupId | Should -Be "$($result.BackupId)"
    }

    It 'records partial failures in the manifest and still backs up later policies' {
        $fixture.Denied = $fixture.Policies[0].Id
        $results = @(Backup-GroupPolicy -DestinationPath $TestDrive)
        $fixture.Lookup.All | Should -BeTrue
        $results.Status | Should -Be @('Failed', 'Backed up')
        $results[0].BackupId | Should -BeNullOrEmpty
        $manifest = Get-Content -LiteralPath $results[0].Manifest -Raw | ConvertFrom-Json
        $manifest[0].Error | Should -Match 'Access denied'
        $manifest[1].Name | Should -Be 'Second'
    }

    It 'does not claim success when Group Policy returns no confirmation' {
        $fixture.Unconfirmed = $fixture.Policies[0].Id
        (Backup-GroupPolicy -DestinationPath $TestDrive -Name First).Status | Should -Be 'Failed'
    }
}
