#Requires -Version 7.4
# The original lab domain and its isolated DNS zone must have aged in real time.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    $server = 'DC01.toolbox.test'
    $directory = Get-ADRootDSE -Server localhost
    $seed = Get-Content -LiteralPath "$PSScriptRoot\age-$LabId.json" -Raw | ConvertFrom-Json
    $cutoff = [datetime]::UtcNow.AddDays(-1)
    if ($DomainName -ne 'toolbox.test' -or $directory.defaultNamingContext -ne 'DC=toolbox,DC=test' -or
        $directory.rootDomainNamingContext -ne $directory.defaultNamingContext -or $directory.dnsHostName -ne $server -or
        '10.77.0.4' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress -or $seed.LabId -cne $LabId -or
        $seed.Created -le 0 -or $seed.Created -gt $cutoff.Ticks) { throw 'Expected the original lab on DC01, staged at least one full day ago.' }

    Invoke-LabCheck -Command 'Get-InactiveDirectoryComputer' -Detail 'Matched SRV01 after at least one day of real inactivity with a recorded logon. Excluded a new computer and the DC.' -Test {
        $member = Get-ADComputer -Identity SRV01 -Server $server -Properties LastLogonDate, PasswordLastSet, WhenCreated
        Assert-Lab ($member.ObjectGUID -eq $seed.Member -and $member.DNSHostName -eq 'SRV01.toolbox.test' -and
            $member.LastLogonDate -and $member.PasswordLastSet -and $member.WhenCreated) 'Expected the original member and recorded activity.'
        foreach ($time in $member.LastLogonDate, $member.PasswordLastSet, $member.WhenCreated) {
            Assert-Lab ($time.ToUniversalTime() -lt $cutoff) 'SRV01 activity is too recent for the one-day threshold.'
        }
        $control = New-ADComputer -Name "PC$LabId" -Enabled:$false -Server $server -PassThru
        try {
            $rows = @(Get-InactiveDirectoryComputer -Server $server -Days 1)
            $row = @($rows | Where-Object ComputerName -EQ SRV01)
            Assert-Lab ($row.Count -eq 1 -and $row[0].DistinguishedName -eq $member.DistinguishedName -and
                $row[0].LastLogonDate -eq $member.LastLogonDate -and $row[0].DaysInactive -ge 1 -and $row[0].Status -eq 'Inactive') 'The aged member was not reported correctly.'
            Assert-Lab ('DC01' -notin $rows.ComputerName -and $control.Name -notin $rows.ComputerName) 'The controller or a new computer was classified as inactive.'
        }
        finally { Remove-ADComputer -Identity $control.ObjectGUID -Server $server -Confirm:$false }
    }

    Invoke-LabCheck -Command 'Remove-StaleDnsRecord' -Detail 'Previewed and deleted only an aged A record at one day. Static and fresh records survived in the lab zone.' -Test {
        $zone = "age-$LabId.test"
        $dns = @{ ComputerName = $server; ZoneName = $zone }
        $request = @{ DnsServer = $server; ZoneName = $zone; RecordType = 'A'; OlderThanDays = 1 }
        $old = @(Get-DnsServerResourceRecord @dns -RRType A)
        Assert-Lab ($old.Count -eq 1 -and $old[0].HostName -eq 'old' -and "$($old[0].RecordData.IPv4Address)" -eq '192.0.2.41' -and
            $old[0].Timestamp -and $old[0].Timestamp.ToUniversalTime().Ticks -eq $seed.Registered -and
            $old[0].Timestamp.ToUniversalTime() -lt $cutoff) 'Unexpected zone contents or the original DNS record is not old enough.'
        Add-DnsServerResourceRecordA @dns -Name fresh -IPv4Address '192.0.2.42' -AgeRecord
        Add-DnsServerResourceRecordA @dns -Name static -IPv4Address '192.0.2.43'
        $preview = @(Remove-StaleDnsRecord @request -ListOnly)
        Assert-Lab ($preview.Count -eq 1 -and $preview[0].Name -eq 'old' -and $preview[0].Result -eq 'Found' -and
            $preview[0].Data -eq '192.0.2.41' -and @(Get-DnsServerResourceRecord @dns -RRType A).Count -eq 3) 'Refusing deletion after an unexpected preview.'
        $removed = @(Remove-StaleDnsRecord @request)
        $remaining = @(Get-DnsServerResourceRecord @dns -RRType A)
        Assert-Lab ($removed.Count -eq 1 -and $removed[0].Name -eq 'old' -and $removed[0].Result -eq 'Deleted' -and
            $remaining.Count -eq 2 -and 'static' -in $remaining.HostName -and 'fresh' -in $remaining.HostName) 'Deletion or preservation of control records failed.'
    }
}
