BeforeAll {
    . (Join-Path $PSScriptRoot .. AdminToolbox.ps1)
    $ConfirmPreference = 'None'
}

Describe 'Round-robin DNS changes' {
    BeforeAll {
        function Get-DnsServerZone {
            param($Name)
            if ($Name -eq 'missing.test') { throw 'Missing zone' }
        }
        function Get-DnsServerResourceRecord {
            $calls.Add('read')
            foreach ($ip in '192.0.2.1', '192.0.2.99') {
                [pscustomobject]@{ HostName = 'app'; RecordType = 'A'; RecordData = @{ IPv4Address = [ipaddress]$ip } }
            }
        }
        function Add-DnsServerResourceRecordA { param($IPv4Address) $calls.Add("add $IPv4Address") }
        function Add-DnsServerResourceRecordAAAA { param($IPv6Address) $calls.Add("add $IPv6Address") }
        function Remove-DnsServerResourceRecord { param($InputObject) $calls.Add("remove $($InputObject.RecordData.IPv4Address)") }
        function Test-DnsBackend { throw 'The test must not contact a backend.' }
    }

    BeforeEach {
        $calls = [Collections.Generic.List[string]]::new()
        $csv = Join-Path $TestDrive 'records.csv'
    }

    It 'combines duplicate CSV rows and replaces each name once' {
        @(
            'ZoneName,RecordName,IPv4,IPv6'
            'example.test,app,192.0.2.1;192.0.2.2,'
            'EXAMPLE.TEST.,APP.,192.0.2.2,2001:0db8::1'
        ) | Set-Content -LiteralPath $csv
        $result = @(Import-DnsRoundRobin -Path $csv -Replace)
        $result.Count | Should -Be 1
        $result[0].Addresses | Should -Be '192.0.2.1, 192.0.2.2, 2001:db8::1'
        $calls -join ',' | Should -Be 'read,add 192.0.2.2,add 2001:db8::1,remove 192.0.2.99'
    }

    It 'merges JSON arrays and preserves existing addresses when replacement is false' {
        $json = Join-Path $TestDrive 'records.json'
        @(
            @{ ZoneName = 'example.test'; RecordName = 'app'; IPv4 = @('192.0.2.2', '192.0.2.3'); ReplaceExisting = 'false' }
            @{ ZoneName = 'example.test'; RecordName = 'App'; IPv4 = @('192.0.2.3'); ReplaceExisting = $false }
        ) | ConvertTo-Json | Set-Content -LiteralPath $json
        $null = Import-DnsRoundRobin -Path $json
        $calls -join ',' | Should -Be 'read,add 192.0.2.2,add 192.0.2.3'
    }

    It 'rejects a later row before making changes for <issue>' -ForEach @(
        @{ issue = 'mixed TTLs'; row = 'example.test,APP,192.0.2.3,30,true'; expected = '*Conflicting*' }
        @{ issue = 'mixed replacement flags'; row = 'example.test,APP,192.0.2.3,60,false'; expected = '*Conflicting*' }
        @{ issue = 'invalid address'; row = 'example.test,api,192.2.3,60,true'; expected = '*complete*' }
        @{ issue = 'wrong IP column'; row = 'example.test,api,2001:db8::1,60,true'; expected = '*wrong IP column*' }
        @{ issue = 'missing zone'; row = 'missing.test,api,192.0.2.3,60,true'; expected = '*Missing zone*' }
    ) {
        'ZoneName,RecordName,IPv4,TTL,ReplaceExisting', 'example.test,app,192.0.2.2,60,true', $row | Set-Content -LiteralPath $csv
        { Import-DnsRoundRobin -Path $csv } | Should -Throw $expected
        $calls.Count | Should -Be 0
    }

    It 'refuses ambiguous IPv4 input <_> in a single replacement' -ForEach @('10.1.2', '010.0.0.1', '0x7f000001') {
        { Set-DnsRoundRobin -ZoneName example.test -RecordName app -Address '192.0.2.3', $_ -Replace } | Should -Throw '*complete*'
        $calls.Count | Should -Be 0
    }
}

Describe 'DHCP lease exclusions' {
    BeforeAll {
        function Get-DhcpServerv4Scope {}
        function Add-DhcpServerv4Scope {
            param($State)
            $calls.Add("create $State")
            [pscustomobject]@{ ScopeId = '192.0.2.0' }
        }
        function Add-DhcpServerv4ExclusionRange { $calls.Add('exclude') }
        function Set-DhcpServerv4OptionValue { $calls.Add('configure') }
        function Set-DhcpServerv4Scope { param($State) $calls.Add("set $State") }
    }

    BeforeEach {
        $calls = [Collections.Generic.List[string]]::new()
        $scope = @{
            Name = 'Test'; StartAddress = '192.0.2.1'; EndAddress = '192.0.2.254'; Router = '192.0.2.1'
            ClientDnsServer = '198.51.100.10', '192.0.2.2'; DnsDomain = 'example.test'
        }
    }

    It 'refuses to create a pool containing the unexcluded router or a secondary DNS server' {
        { New-DhcpScope @scope } | Should -Throw '*Exclude*192.0.2.1*'
        { New-DhcpScope @scope -ExcludeFrom 192.0.2.1 -ExcludeTo 192.0.2.1 } | Should -Throw '*Exclude*192.0.2.2*'
        $calls.Count | Should -Be 0
    }

    It 'applies exclusions and options before enabling leases' {
        New-DhcpScope @scope -ExcludeFrom 192.0.2.1 -ExcludeTo 192.0.2.2
        $calls -join ',' | Should -Be 'create InActive,exclude,configure,set Active'
    }
}

Describe 'AD site link replication hours' {
    BeforeAll {
        function Set-ADReplicationSiteLink { param($ReplicationSchedule) $schedules.Add($ReplicationSchedule) }
        function Get-SiteLink {}
    }
    BeforeEach { $schedules = [Collections.Generic.List[object]]::new() }

    It 'rejects an empty interval' {
        { Set-SiteLink -StartHour 9 -EndHour 9 } | Should -Throw '*later*'
        $schedules.Count | Should -Be 0
    }

    # The .NET schedule type is Windows-only. No AD server or RSAT module is needed.
    It 'ends at 17:00 without enabling the next quarter-hour' -Skip:(-not $IsWindows) {
        Set-SiteLink -StartHour 9 -EndHour 17
        $slots = $schedules[0].RawSchedule
        $slots[0, 9, 0] | Should -BeTrue
        $slots[0, 16, 3] | Should -BeTrue
        $slots[0, 17, 0] | Should -BeFalse
    }
}
