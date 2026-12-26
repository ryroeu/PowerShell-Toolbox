#Requires -Version 7.4
# Keep fixture variables out of the other guest checks.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or $LabId -cnotmatch '^[a-f0-9]{12}$') {
        throw 'Network checks require the disposable SRV01 member and a valid lab ID.'
    }
    $member = Get-CimInstance -ClassName Win32_ComputerSystem
    $localIPs = @(Get-NetIPAddress -AddressFamily IPv4 | ForEach-Object IPAddress)
    if ($member.DomainRole -ne 3 -or $member.Domain -ne $DomainName -or '10.77.0.6' -notin $localIPs -or ($localIPs -like '198.51.100.*')) {
        throw 'Unexpected member domain, server role or IPv4 configuration.'
    }
    $dnsHost = "dc01.$DomainName"
    $dnsIPs = @(Resolve-DnsName -Name $dnsHost -Type A -DnsOnly | Where-Object Type -EQ A | ForEach-Object IPAddress)
    if ($dnsIPs.Count -ne 1 -or $dnsIPs[0] -ne '10.77.0.4') { throw 'DC01 did not resolve to the lab DNS server.' }

    $zone = "tbx-$LabId.test"
    $dns = @{ ComputerName = $dnsHost; ZoneName = $zone }
    $dhcpHost = "srv01.$DomainName"
    $scopeId = '198.51.100.0'
    $scopeName = "tbx-$LabId"
    $leaseIP = '198.51.100.20'
    $clientId = '02-00-5E-00-53-20'
    $fixture = @{ ZoneCreated = $false; RoleReady = $false; ScopeReady = $false; LeaseAdded = $false }
    $scratch = (New-Item -ItemType Directory -Path (Join-Path $env:TEMP "tbx-$LabId-$([guid]::NewGuid())")).FullName
    $csv = Join-Path $scratch 'dns.csv'
    $xml = Join-Path $scratch 'dhcp.xml'
    try {
        Invoke-LabCheck -Command 'Get-DnsZoneRecord' -Detail 'Read a known A record and TTL from a new private test zone on DC01.' -Test {
            # Creation must succeed before any tool can modify or remove this zone.
            Add-DnsServerPrimaryZone -ComputerName $dnsHost -Name $zone -ReplicationScope Domain -DynamicUpdate None -ErrorAction Stop
            $fixture.ZoneCreated = $true
            Add-DnsServerResourceRecordA @dns -Name 'seed' -IPv4Address '192.0.2.9' -TimeToLive ([timespan]::FromMinutes(5))
            $records = @(Get-DnsZoneRecord -DnsServer $dnsHost -ZoneName $zone -RecordType A)
            $seed = @($records | Where-Object Name -EQ 'seed')
            Assert-Lab -Condition ($seed.Count -eq 1 -and $seed[0].Zone -eq $zone -and $seed[0].Data -eq '192.0.2.9') -Message 'The seed A record was missing or incorrect.'
            Assert-Lab -Condition ($seed[0].TimeToLive -eq '00:05:00' -and -not ($records | Where-Object Type -NE 'A')) -Message 'The TTL or A-record filter was incorrect.'
        }

        if ($fixture.ZoneCreated) {
            Invoke-LabCheck -Command 'Set-DnsRoundRobin' -Detail 'Replaced one A record with two and repeated the same request.' -Test {
                Add-DnsServerResourceRecordA @dns -Name 'web' -IPv4Address '192.0.2.99'
                $result = Set-DnsRoundRobin -DnsServer $dnsHost -ZoneName $zone -RecordName 'web' -Address '192.0.2.10', '192.0.2.11' -Replace -Check None
                $again = Set-DnsRoundRobin -DnsServer $dnsHost -ZoneName $zone -RecordName 'web' -Address '192.0.2.10', '192.0.2.11' -Replace -Check None
                $records = Get-DnsServerResourceRecord @dns -Name 'web' -RRType A
                $ips = @($records | ForEach-Object { "$($_.RecordData.IPv4Address)" } | Sort-Object)
                Assert-Lab -Condition (($ips -join ',') -eq '192.0.2.10,192.0.2.11' -and $result.Removed -eq '192.0.2.99') -Message 'The replacement left unexpected A records.'
                Assert-Lab -Condition (-not $again.Added -and -not $again.Removed) -Message 'Repeating an identical update changed DNS.'
            }

            Invoke-LabCheck -Command 'Import-DnsRoundRobin' -Detail 'Verified merged IPv4 and IPv6 rows and a second CSV name on DC01.' -Test {
                Add-DnsServerResourceRecordA @dns -Name 'bulk' -IPv4Address '192.0.2.99'
                @(
                    'ZoneName,RecordName,IPv4,IPv6,TTL'
                    "$zone,bulk,192.0.2.21,,120"
                    "$zone,BULK,,2001:db8::21,120"
                    "$zone,other,192.0.2.22,,120"
                ) | Set-Content -LiteralPath $csv
                $updates = @(Import-DnsRoundRobin -DnsServer $dnsHost -Path $csv -Replace)
                $bulk = @(Get-DnsServerResourceRecord @dns -Name 'bulk')
                $other = Get-DnsServerResourceRecord @dns -Name 'other' -RRType A
                Assert-Lab -Condition ($updates.Count -eq 2 -and $bulk.Count -eq 2) -Message 'The import did not merge repeated names.'
                Assert-Lab -Condition ("$($other.RecordData.IPv4Address)" -eq '192.0.2.22') -Message 'The second imported name was incorrect.'
                $v4 = $bulk | Where-Object RecordType -EQ 'A'
                $v6 = $bulk | Where-Object RecordType -EQ 'AAAA'
                Assert-Lab -Condition ("$($v4.RecordData.IPv4Address)" -eq '192.0.2.21' -and "$($v6.RecordData.IPv6Address)" -eq '2001:db8::21') -Message 'The merged addresses were incorrect.'
                Assert-Lab -Condition ($v4.TimeToLive.TotalSeconds -eq 120 -and $v6.TimeToLive.TotalSeconds -eq 120) -Message 'Unexpected TTL on the merged records.'
            }

            Invoke-LabCheck -Command 'Remove-StaleDnsRecord' -Detail 'Checked that static and newly timestamped records survive. No aged record was available.' -Test {
                Add-DnsServerResourceRecordA @dns -Name 'static' -IPv4Address '192.0.2.30'
                Add-DnsServerResourceRecordA @dns -Name 'fresh' -IPv4Address '192.0.2.31' -AgeRecord
                $preview = @(Remove-StaleDnsRecord -DnsServer $dnsHost -ZoneName $zone -RecordType A -OlderThanDays 1 -ListOnly)
                Assert-Lab -Condition ($preview.Count -eq 0) -Message 'The preview selected records in a new zone.'
                $changes = @(Remove-StaleDnsRecord -DnsServer $dnsHost -ZoneName $zone -RecordType A -OlderThanDays 1)
                $fixed = Get-DnsServerResourceRecord @dns -Name 'static' -RRType A
                $fresh = Get-DnsServerResourceRecord @dns -Name 'fresh' -RRType A
                Assert-Lab -Condition ($changes.Count -eq 0 -and -not $fixed.Timestamp -and $fresh.Timestamp -gt (Get-Date).AddDays(-1)) -Message 'Static and recent records must survive cleanup.'
            }

            Invoke-LabCheck -Command 'Remove-DomainControllerDnsRecord' -Detail 'Previewed and deleted a fictitious controller address and alias, preserving an unrelated record.' -Test {
                $retired = "retired.$zone"
                Add-DnsServerResourceRecordA @dns -Name 'retired' -IPv4Address '192.0.2.40'
                Add-DnsServerResourceRecordCName @dns -Name 'alias' -HostNameAlias "$retired."
                Add-DnsServerResourceRecordA @dns -Name 'keep' -IPv4Address '192.0.2.41'
                $preview = @(Remove-DomainControllerDnsRecord -DnsServer $dnsHost -ZoneName $zone -DomainController $retired -IPAddress '192.0.2.40' -ListOnly)
                $before = @(Get-DnsServerResourceRecord @dns | Where-Object HostName -In 'retired', 'alias')
                Assert-Lab -Condition ($before.Count -eq 2 -and (($preview.Name | Sort-Object) -join ',') -eq 'alias,retired') -Message 'The preview was incorrect or changed records.'
                $changes = @(Remove-DomainControllerDnsRecord -DnsServer $dnsHost -ZoneName $zone -DomainController $retired -IPAddress '192.0.2.40')
                $remaining = @(Get-DnsServerResourceRecord @dns | ForEach-Object HostName)
                Assert-Lab -Condition ($changes.Count -eq 2 -and -not ($changes | Where-Object Result -NE 'Deleted')) -Message 'The tool did not report both deletions.'
                Assert-Lab -Condition ('keep' -in $remaining -and 'retired' -notin $remaining -and 'alias' -notin $remaining) -Message 'The deletion missed a target or removed an unrelated record.'
            }
        }
        else {
            foreach ($tool in 'Set-DnsRoundRobin', 'Import-DnsRoundRobin', 'Remove-StaleDnsRecord', 'Remove-DomainControllerDnsRecord') {
                Skip-LabCheck -Command $tool -Reason 'The disposable DNS zone could not be created.'
            }
        }
        Skip-LabCheck -Command 'Set-AzureCaaRecord' -Reason 'This lab has Windows DNS only and no Azure DNS zone.'

        Invoke-LabCheck -Command 'Register-DnsName' -Detail 'Requested registration and verified the member A record on DC01. The record may already have existed.' -Test {
            $null = Register-DnsName -ErrorAction Stop
            $deadline = (Get-Date).AddSeconds(90)
            do {
                $memberIPs = @(Get-DnsServerResourceRecord -ComputerName $dnsHost -ZoneName $DomainName -RRType A |
                    Where-Object HostName -EQ 'SRV01' | ForEach-Object { "$($_.RecordData.IPv4Address)" })
                if ('10.77.0.6' -in $memberIPs) { break }
                Start-Sleep -Seconds 3
            } while ((Get-Date) -lt $deadline)
            Assert-Lab -Condition ('10.77.0.6' -in $memberIPs) -Message 'DC01 did not return the expected SRV01 A record.'
        }

        Invoke-LabCheck -Command 'Install-DhcpRole' -Detail 'Verified a new local DHCP role, directory authorization, service and DNS update settings.' -Test {
            Assert-Lab -Condition (-not (Get-WindowsFeature -Name DHCP).Installed) -Message 'Refusing to modify a pre-existing DHCP server.'
            $install = Install-DhcpRole -DnsName $dhcpHost -IPAddress '10.77.0.6'
            $deadline = (Get-Date).AddSeconds(60)
            do {
                $authorized = @(Get-DhcpServerInDC | Where-Object { $_.DnsName -eq $dhcpHost -and "$($_.IPAddress)" -eq '10.77.0.6' })
                if ($authorized.Count -eq 1 -and (Get-Service -Name DHCPServer).Status -eq 'Running') { break }
                Start-Sleep -Seconds 3
            } while ((Get-Date) -lt $deadline)
            Assert-Lab -Condition ($install.Authorized -and $authorized.Count -eq 1) -Message 'The DHCP server was not authorized as SRV01.'
            Assert-Lab -Condition ((Get-WindowsFeature -Name DHCP).Installed -and (Get-Service -Name DHCPServer).Status -eq 'Running') -Message 'The DHCP role was not installed and running.'
            $settings = Get-DhcpServerv4DnsSetting
            Assert-Lab -Condition ($settings.DynamicUpdates -eq 'Always' -and $settings.DeleteDnsRRonLeaseExpiry) -Message 'Unexpected DHCP DNS update settings.'
            $fixture.RoleReady = $true
        }

        if ($fixture.RoleReady) {
            Invoke-LabCheck -Command 'New-DhcpScope' -Detail 'Verified TEST-NET-2 range, exclusions, router, DNS servers and domain.' -Test {
                Assert-Lab -Condition (@(Get-DhcpServerv4Scope).Count -eq 0) -Message 'The new lab server unexpectedly has existing DHCP scopes.'
                $pool = @{
                    StartAddress = '198.51.100.1'; EndAddress = '198.51.100.100'; PrefixLength = 24
                    Router = '198.51.100.1'; ExcludeFrom = '198.51.100.1'; ExcludeTo = '198.51.100.9'
                    ClientDnsServer = '10.77.0.4', '10.77.0.5'; DnsDomain = $DomainName
                }
                $created = New-DhcpScope -Name $scopeName @pool
                $actual = Get-DhcpServerv4Scope -ScopeId $scopeId
                $exclude = Get-DhcpServerv4ExclusionRange -ScopeId $scopeId
                $options = Get-DhcpServerv4OptionValue -ScopeId $scopeId -OptionId 3, 6, 15
                Assert-Lab -Condition ($created.Scope -eq $scopeId -and $actual.Name -eq $scopeName) -Message 'Unexpected DHCP scope identity.'
                Assert-Lab -Condition ($actual.State -eq 'Active' -and "$($actual.SubnetMask)" -eq '255.255.255.0') -Message 'The expected /24 DHCP scope was not active.'
                Assert-Lab -Condition ("$($exclude.StartRange)" -eq '198.51.100.1' -and "$($exclude.EndRange)" -eq '198.51.100.9') -Message 'The router was not excluded as expected.'
                $expected = @{ 3 = '198.51.100.1'; 6 = '10.77.0.4,10.77.0.5'; 15 = $DomainName }
                foreach ($id in $expected.Keys) {
                    $value = ($options | Where-Object OptionId -EQ $id).Value -join ','
                    Assert-Lab -Condition ($value -eq $expected[$id]) -Message "Unexpected DHCP option $id."
                }
                $fixture.ScopeReady = $true
            }
        }
        else { Skip-LabCheck -Command 'New-DhcpScope' -Reason 'No newly installed and verified DHCP role.' }

        if (-not $fixture.ScopeReady) {
            foreach ($tool in 'Get-DhcpScopeReport', 'Get-DhcpLeaseReport', 'Export-DhcpConfiguration') {
                Skip-LabCheck -Command $tool -Reason 'The disposable DHCP scope was not verified.'
            }
            return
        }
        Invoke-LabCheck -Command 'Get-DhcpScopeReport' -Detail 'Compared the unused scope range and capacity with server statistics.' -Test {
            $report = @(Get-DhcpScopeReport -DhcpServer $dhcpHost | Where-Object Scope -EQ $scopeId)
            $stats = Get-DhcpServerv4ScopeStatistics -ScopeId $scopeId
            Assert-Lab -Condition ($report.Count -eq 1 -and $report[0].Name -eq $scopeName) -Message 'Expected one row for the lab scope.'
            Assert-Lab -Condition ($report[0].From -eq '198.51.100.1' -and $report[0].To -eq '198.51.100.100') -Message 'The reported DHCP range was incorrect.'
            Assert-Lab -Condition ($report[0].InUse -eq 0 -and $report[0].Free -gt 0 -and $report[0].Free -eq $stats.Free -and $report[0].PercentUsed -eq 0) -Message 'Unexpected scope statistics.'
        }

        # Insert a test lease directly into the server database. Do not request or renew a client lease.
        try {
            $synthetic = @{
                ScopeId = $scopeId; IPAddress = $leaseIP; ClientId = $clientId; HostName = "client.$zone"
                AddressState = 'Active'; LeaseExpiryTime = (Get-Date).AddHours(1); DnsRR = 'NoRegistration'; DnsRegistration = 'NotApplicable'
            }
            Add-DhcpServerv4Lease @synthetic -ErrorAction Stop
            $fixture.LeaseAdded = $true
        }
        catch { Skip-LabCheck -Command 'Get-DhcpLeaseReport' -Reason "The server could not seed a synthetic lease. $($_.Exception.Message)" }
        if ($fixture.LeaseAdded) {
            Invoke-LabCheck -Command 'Get-DhcpLeaseReport' -Detail 'Verified a synthetic database lease only. No DHCP broadcast or real client.' -Test {
                $leases = @(Get-DhcpLeaseReport -DhcpServer $dhcpHost -ScopeId $scopeId)
                Assert-Lab -Condition ($leases.Count -eq 1 -and $leases[0].Scope -eq $scopeId) -Message 'Expected one lease in the lab scope.'
                Assert-Lab -Condition ($leases[0].IPAddress -eq $leaseIP -and $leases[0].ClientId -eq $clientId) -Message 'The report returned an unexpected address or client.'
                Assert-Lab -Condition ($leases[0].AddressState -eq 'Active' -and $leases[0].LeaseExpiryTime -gt (Get-Date)) -Message 'The synthetic lease was not active.'
            }
        }

        Invoke-LabCheck -Command 'Export-DhcpConfiguration' -Detail 'Parsed the exported scope XML and checked the synthetic lease when present.' -Test {
            $export = Export-DhcpConfiguration -DestinationPath $xml -ScopeId $scopeId -DhcpServer $dhcpHost
            Assert-Lab -Condition ($export.File -eq $xml -and (Get-Item -LiteralPath $xml).Length -gt 0) -Message 'No DHCP export was written.'
            $document = [xml]::new()
            $document.Load($xml)
            $scope = $document.SelectSingleNode("//*[local-name()='Scope' and *[local-name()='ScopeId' and text()='$scopeId']]")
            Assert-Lab -Condition ($null -ne $scope -and $scope.Name -eq $scopeName) -Message 'The exported XML did not contain the expected lab scope.'
            Assert-Lab -Condition ($scope.StartRange -eq '198.51.100.1' -and $scope.EndRange -eq '198.51.100.100') -Message 'Unexpected address range in the exported XML.'
            if ($fixture.LeaseAdded) {
                $lease = $scope.SelectSingleNode(".//*[local-name()='Lease']/*[local-name()='IPAddress' and text()='$leaseIP']")
                Assert-Lab -Condition ($null -ne $lease) -Message 'The exported XML omitted the synthetic lease.'
            }
        }
    }
    finally {
        # The disposable server and its role are removed by the lab teardown.
        try {
            if ($fixture.ZoneCreated) { Remove-DnsServerZone -ComputerName $dnsHost -Name $zone -Force -ErrorAction Stop }
        }
        finally {
            foreach ($file in $csv, $xml) {
                if (Test-Path -LiteralPath $file -PathType Leaf) { Remove-Item -LiteralPath $file -Force }
            }
            Remove-Item -LiteralPath $scratch
        }
    }
}
