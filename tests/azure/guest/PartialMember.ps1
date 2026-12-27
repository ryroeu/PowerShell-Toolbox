#Requires -Version 7.4
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    $member = Get-CimInstance Win32_ComputerSystem
    $server = 'DC01.toolbox.test'
    $addresses = @(Resolve-DnsName -Name $server -Type A -DnsOnly | Where-Object Type -EQ A)
    if ($DomainName -ne 'toolbox.test' -or $member.Domain -ne $DomainName -or $member.DomainRole -ne 3 -or
        '10.77.0.6' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress -or
        $addresses.Count -ne 1 -or $addresses[0].IPAddress -ne '10.77.0.4' -or
        -not (Test-ComputerSecureChannel -Server $server)) { throw 'Expected the disposable SRV01 member and DC01.' }

    $feature = Get-WindowsFeature -Name Telnet-Client
    if ($feature.Name -ne 'Telnet-Client' -or $feature.InstallState -ne 'Available') {
        foreach ($command in 'Add-WindowsComponent', 'Remove-WindowsComponent') {
            Skip-LabCheck -Command $command -Reason 'Expected an absent Telnet client with a local payload.'
        }
    }
    else {
        Invoke-LabCheck -Command 'Add-WindowsComponent' -Detail 'Installed the absent Telnet client on SRV01 and verified its Server Manager state.' -Test {
            $row = Add-WindowsComponent -Name Telnet-Client
            Assert-Lab ($row.Success -and $row.Feature -eq 'Telnet-Client' -and (Get-WindowsFeature -Name Telnet-Client).Installed) 'Telnet client was not installed.'
        }
        if ((Get-WindowsFeature -Name Telnet-Client).Installed) {
            Invoke-LabCheck -Command 'Remove-WindowsComponent' -Detail 'Removed the newly installed Telnet client. The payload remained available.' -Test {
                $row = Remove-WindowsComponent -Name Telnet-Client
                Assert-Lab ($row.Success -and $row.Feature -eq 'Telnet-Client' -and
                    (Get-WindowsFeature -Name Telnet-Client).InstallState -eq 'Available') 'The Telnet client did not return to its initial state.'
            }
        }
        else { Skip-LabCheck -Command 'Remove-WindowsComponent' -Reason 'No newly installed client to remove.' }
    }

    Invoke-LabCheck -Command 'Add-ServerManagementTool' -Detail 'Installed the absent DHCP management tools and verified RSAT-DHCP without installing a DHCP server.' -Test {
        Assert-Lab ((Get-WindowsFeature -Name RSAT-DHCP).InstallState -eq 'Available' -and
            -not (Get-WindowsFeature -Name DHCP).Installed) 'Expected available DHCP tools and no DHCP role.'
        $row = Add-ServerManagementTool -Tool DHCP
        Assert-Lab ($row.Tool -eq 'DHCP' -and $row.State -eq 'Installed' -and
            (Get-WindowsFeature -Name RSAT-DHCP).Installed -and -not (Get-WindowsFeature -Name DHCP).Installed) 'Unexpected DHCP tools or server state.'
    }

    Invoke-LabCheck -Command 'Register-DnsName' -Detail 'Confirmed the SRV01 A record was absent on DC01, then observed registration of 10.77.0.6.' -Test {
        $dns = @{ ComputerName = $server; ZoneName = $DomainName; RRType = 'A' }
        $before = @(Get-DnsServerResourceRecord @dns | Where-Object HostName -EQ SRV01)
        if ($before.Count) {
            Assert-Lab ($before.Count -eq 1 -and "$($before[0].RecordData.IPv4Address)" -eq '10.77.0.6' -and
                $before[0].Timestamp) 'Refusing to remove an unexpected or static A record.'
            Remove-DnsServerResourceRecord -ComputerName $server -ZoneName $DomainName -InputObject $before[0] -Force
        }
        try {
            Assert-Lab (@(Get-DnsServerResourceRecord @dns | Where-Object HostName -EQ SRV01).Count -eq 0) 'The member record was already present before registration.'
            $null = Register-DnsName
            $deadline = (Get-Date).AddSeconds(120)
            do {
                $after = @(Get-DnsServerResourceRecord @dns | Where-Object HostName -EQ SRV01)
                if ($after.Count) { break }
                Start-Sleep -Seconds 3
            } until ((Get-Date) -ge $deadline)
            Assert-Lab ($after.Count -eq 1 -and "$($after[0].RecordData.IPv4Address)" -eq '10.77.0.6') 'The expected member address was not registered.'
        }
        finally {
            # Keep the member reachable for the subsequent WinRM suite even after a failed registration.
            if ($before.Count -and -not (Get-DnsServerResourceRecord @dns | Where-Object HostName -EQ SRV01)) {
                Add-DnsServerResourceRecordA -ComputerName $server -ZoneName $DomainName -Name SRV01 -IPv4Address '10.77.0.6' -AgeRecord
            }
        }
    }
}
