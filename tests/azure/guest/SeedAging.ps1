#Requires -Version 7.4
# Preparation only. No command receives a pass until the follow-up on DC01.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    $server = 'DC01.toolbox.test'
    $directory = Get-ADRootDSE -Server localhost
    if ($DomainName -ne 'toolbox.test' -or $directory.defaultNamingContext -ne 'DC=toolbox,DC=test' -or
        $directory.rootDomainNamingContext -ne $directory.defaultNamingContext -or $directory.dnsHostName -ne $server -or
        '10.77.0.4' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) { throw 'Expected the disposable DC01 directory and DNS server.' }

    $member = Get-ADComputer -Server $server -Identity SRV01 -Properties LastLogonDate, PasswordLastSet
    if ($member.DNSHostName -ne 'SRV01.toolbox.test' -or -not $member.LastLogonDate -or -not $member.PasswordLastSet) {
        throw 'SRV01 must have a recorded domain logon and password set time before staging the inactivity check.'
    }
    $zone = "age-$LabId.test"
    $dns = @{ ComputerName = $server; ZoneName = $zone }
    # Never adopt an existing zone. Preserve a timestamped record across deallocation.
    Add-DnsServerPrimaryZone -ComputerName $server -Name $zone -ReplicationScope Domain -DynamicUpdate None
    Add-DnsServerResourceRecordA @dns -Name old -IPv4Address '192.0.2.41' -AgeRecord
    $seed = Get-DnsServerResourceRecord @dns -Name old -RRType A
    if (-not $seed.Timestamp -or "$($seed.RecordData.IPv4Address)" -ne '192.0.2.41') { throw 'Missing timestamped DNS fixture.' }
    @{
        LabId = $LabId
        Member = $member.ObjectGUID
        Registered = $seed.Timestamp.ToUniversalTime().Ticks
        Created = [datetime]::UtcNow.Ticks
    } | ConvertTo-Json | Out-File -LiteralPath "$PSScriptRoot\age-$LabId.json" -Encoding utf8 -NoClobber
}
