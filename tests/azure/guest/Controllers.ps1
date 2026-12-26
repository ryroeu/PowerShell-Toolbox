#Requires -Version 7.4
# Dot-sourced by the guest runner once both disposable domain controllers are online.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or $LabId -cnotmatch '^[a-f0-9]{12}$') {
        throw 'Controller checks require DC01 in the toolbox.test lab.'
    }
    $controllerPrimary = "DC01.$DomainName"
    $controllerSecondary = "DC02.$DomainName"
    $controllerPartition = 'DC=toolbox,DC=test'
    # Do this outside Invoke-LabCheck. A failed inventory test must never permit a policy write in another forest.
    $localDirectory = Get-ADRootDSE -Server 'localhost'
    $created = (Get-ADObject -Identity $controllerPartition -Server 'localhost' -Properties whenCreated).whenCreated
    $peers = @(Get-ADDomainController -Server 'localhost' -Filter *)
    if ($localDirectory.defaultNamingContext -ne $controllerPartition -or $localDirectory.rootDomainNamingContext -ne $controllerPartition -or
        $localDirectory.dnsHostName -ne $controllerPrimary -or $peers.Count -ne 2 -or
        $controllerPrimary -notin $peers.HostName -or $controllerSecondary -notin $peers.HostName -or
        -not $created -or $created -lt (Get-Date).AddDays(-2) -or $created -gt (Get-Date).AddMinutes(5)) {
        throw 'Controller changes require a fresh toolbox.test forest with the expected two controllers.'
    }

    $controllerAddresses = @{ $controllerPrimary = '10.77.0.4'; $controllerSecondary = '10.77.0.5' }
    if ($controllerAddresses[$controllerPrimary] -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'DC01 does not have the lab address.'
    }
    foreach ($server in $controllerAddresses.Keys) {
        $addresses = @(Resolve-DnsName -Name $server -Type A -DnsOnly | Where-Object Type -EQ A | ForEach-Object IPAddress)
        if ($addresses.Count -ne 1 -or $addresses[0] -ne $controllerAddresses[$server]) { throw "$server did not resolve to the lab address." }
    }

    Invoke-LabCheck -Command 'Get-DomainControllerList' -Test {
        foreach ($server in $controllerAddresses.Keys) {
            $inventory = @(Get-DomainControllerList -Server $server -Credential $LabCredential)
            Assert-Lab -Condition ($inventory.Count -eq 2) -Message "$server did not report two controllers."
            foreach ($name in $controllerAddresses.Keys) {
                $dc = @($inventory | Where-Object HostName -EQ $name)
                Assert-Lab -Condition ($dc.Count -eq 1 -and $dc[0].IPv4Address -eq $controllerAddresses[$name]) -Message "$server returned the wrong address for $name."
                Assert-Lab -Condition ($dc[0].IsReadOnly -eq $false -and $dc[0].Site -and $dc[0].OperatingSystem -like '*Server*2025*') -Message "Unexpected controller metadata for $name."
            }
        }
    }

    Invoke-LabCheck -Command 'Get-FsmoRole' -Test {
        foreach ($server in $controllerPrimary, $controllerSecondary) {
            $roles = Get-FsmoRole -Server $server -Credential $LabCredential
            foreach ($role in 'SchemaMaster', 'DomainNamingMaster', 'PDCEmulator', 'RIDMaster', 'InfrastructureMaster') {
                Assert-Lab -Condition ($roles.$role -eq $controllerPrimary) -Message "$server did not identify DC01 as $role."
            }
        }
    }

    Invoke-LabCheck -Command 'Start-Replication' -Detail 'Verify that an empty OU created on DC01 reaches DC02 with the same object GUID.' -Test {
        # An empty OU with a unique ID proves a real change arrived at DC02 independently of repadmin's output.
        $domain = Get-ADDomain -Server $controllerPrimary -Credential $LabCredential -ErrorAction Stop
        Assert-Lab -Condition ($domain.DistinguishedName -eq $controllerPartition -and $domain.PDCEmulator -eq $controllerPrimary) -Message 'Unexpected replication source.'
        $name = "Toolbox-$LabId-$([guid]::NewGuid().ToString('N'))"
        $probe = New-ADOrganizationalUnit -Name $name -Path $controllerPartition -ProtectedFromAccidentalDeletion:$false -PassThru -Server $controllerPrimary -Credential $LabCredential -ErrorAction Stop
        try {
            $null = Start-Replication -DomainController $controllerPrimary -RecalculateTopology
            $deadline = [datetime]::UtcNow.AddSeconds(60)
            do {
                $received = Get-ADOrganizationalUnit -LDAPFilter "(ou=$name)" -SearchBase $controllerPartition -SearchScope OneLevel -Server $controllerSecondary -Credential $LabCredential -ErrorAction Stop
                if ($received.ObjectGUID -eq $probe.ObjectGUID) { break }
                Start-Sleep -Seconds 2
            } while ([datetime]::UtcNow -lt $deadline)
            Assert-Lab -Condition ($null -ne $received -and $received.ObjectGUID -eq $probe.ObjectGUID) -Message 'DC02 did not receive the test OU from DC01.'
        }
        finally {
            Remove-ADOrganizationalUnit -Identity $probe.ObjectGUID -Server $controllerPrimary -Credential $LabCredential -Confirm:$false -ErrorAction Stop
        }
    }

    Invoke-LabCheck -Command 'Get-ReplicationStatus' -Test {
        $rows = @(Get-ReplicationStatus -Server $controllerPrimary -Credential $LabCredential)
        foreach ($receiver in 'DC01', 'DC02') {
            $sourceDC = if ($receiver -eq 'DC01') { 'DC02' } else { 'DC01' }
            $link = @($rows | Where-Object { $_.Partition -eq $controllerPartition -and $_.Receives -eq $receiver -and $_.From -eq $sourceDC })
            Assert-Lab -Condition ($link.Count -eq 1) -Message "Missing domain replication from $sourceDC to $receiver."
            Assert-Lab -Condition ($link[0].Result -eq 'OK' -and $link[0].ConsecutiveReplicationFailures -eq 0 -and $link[0].LastReplicationSuccess -gt [datetime]::MinValue) -Message "Unhealthy replication from $sourceDC to $receiver."
        }
        $failures = @(Get-ReplicationStatus -Server $controllerSecondary -Credential $LabCredential -OnlyProblems)
        Assert-Lab -Condition ($failures.Count -eq 0) -Message 'The problems-only report found replication failures.'
    }

    Invoke-LabCheck -Command 'Get-ReplicationDetail' -Test {
        $partners = (Get-ReplicationDetail -Report Partners -DomainController $controllerPrimary) -join [Environment]::NewLine
        Assert-Lab -Condition ($partners -match 'DC02' -and $partners.Contains($controllerPartition, [StringComparison]::OrdinalIgnoreCase)) -Message 'Repadmin did not report the DC02 domain partition.'
        $summary = (Get-ReplicationDetail -Report Summary -DomainController '*') -join [Environment]::NewLine
        Assert-Lab -Condition ($summary -match 'DC01' -and $summary -match 'DC02') -Message 'The replication summary omitted a controller.'
    }

    Invoke-LabCheck -Command 'Test-DomainControllerPort' -Test {
        $services = @(Test-DomainControllerPort -DomainController $controllerSecondary)
        foreach ($name in 'DNS', 'Kerberos', 'LDAP', 'File sharing') {
            $service = @($services | Where-Object Service -EQ $name)
            Assert-Lab -Condition ($service.Count -eq 1 -and $service[0].Target -eq $controllerSecondary -and $service[0].Reachable) -Message "DC02 did not answer the $name check."
        }
    }

    Invoke-LabCheck -Command 'Get-DomainPasswordPolicy' -Test {
        $native = Get-ADDefaultDomainPasswordPolicy -Identity $controllerPartition -Server $controllerPrimary -Credential $LabCredential -ErrorAction Stop
        $policy = @(Get-DomainPasswordPolicy -Server $controllerPrimary -Credential $LabCredential | Where-Object AppliesTo -EQ 'Everyone else')
        Assert-Lab -Condition ($policy.Count -eq 1 -and $policy[0].MinimumLength -eq $native.MinPasswordLength -and $policy[0].MaximumAgeDays -eq $native.MaxPasswordAge.TotalDays) -Message 'The default domain policy disagrees with Active Directory.'
        Assert-Lab -Condition ($policy[0].LockoutAfter -eq $native.LockoutThreshold -and $policy[0].ReversibleEncryptionEnabled -eq $native.ReversibleEncryptionEnabled) -Message 'The reported lockout or reversible encryption setting is wrong.'
    }

    Invoke-LabCheck -Command 'Set-DomainPasswordPolicy' -Detail 'Verify all nine preset fields on DC01 and restore the original settings.' -Test {
        $domain = Get-ADDomain -Server $controllerPrimary -Credential $LabCredential -ErrorAction Stop
        Assert-Lab -Condition ($domain.DistinguishedName -eq $controllerPartition -and $domain.PDCEmulator -eq $controllerPrimary) -Message 'Refusing a policy test outside the lab domain.'
        $original = Get-ADDefaultDomainPasswordPolicy -Identity $controllerPartition -Server $controllerPrimary -Credential $LabCredential -ErrorAction Stop
        $preset = @{
            MinPasswordLength = 12; MaxPasswordAge = [timespan]::FromDays(180); MinPasswordAge = [timespan]::FromDays(1)
            PasswordHistoryCount = 9; LockoutThreshold = 5; LockoutDuration = [timespan]::FromMinutes(30)
            LockoutObservationWindow = [timespan]::FromMinutes(20); ComplexityEnabled = $true; ReversibleEncryptionEnabled = $false
        }
        $restore = @{}
        foreach ($field in $preset.Keys) {
            Assert-Lab -Condition ($null -ne $original.$field) -Message "Cannot capture the original value of $field."
            $restore[$field] = $original.$field
        }
        try {
            $applied = Set-DomainPasswordPolicy -Server $controllerPrimary -Credential $LabCredential
            $current = Get-ADDefaultDomainPasswordPolicy -Identity $controllerPartition -Server $controllerPrimary -Credential $LabCredential -ErrorAction Stop
            foreach ($field in $preset.Keys) {
                Assert-Lab -Condition ($current.$field -eq $preset[$field]) -Message "The toolbox preset set an unexpected value for $field."
            }
            Assert-Lab -Condition ($applied.MinimumLength -eq 12 -and $applied.Complexity -eq $true -and $applied.ReversibleEncryptionEnabled -eq $false) -Message 'The toolbox did not report the applied policy.'
        }
        finally {
            # Restore the original TimeSpan values directly, without rounding through the toolbox's day/minute inputs.
            Set-ADDefaultDomainPasswordPolicy -Identity $controllerPartition -Server $controllerPrimary -Credential $LabCredential @restore -Confirm:$false -ErrorAction Stop
            $restored = Get-ADDefaultDomainPasswordPolicy -Identity $controllerPartition -Server $controllerPrimary -Credential $LabCredential -ErrorAction Stop
            foreach ($field in $restore.Keys) {
                Assert-Lab -Condition ($restored.$field -eq $restore[$field]) -Message "Failed to restore the original value of $field."
            }
        }
    }

    Invoke-LabCheck -Command 'Export-GroupPolicyReport' -Test {
        $path = Join-Path ([IO.Path]::GetTempPath()) "Toolbox-$LabId-$([guid]::NewGuid()).html"
        try {
            $report = Export-GroupPolicyReport -Domain $DomainName -Server $controllerPrimary -DestinationPath $path
            Assert-Lab -Condition ($report.File -eq $path -and $report.SizeKB -gt 0) -Message 'Missing or empty domain Group Policy report.'
            $html = Get-Content -LiteralPath $path -Raw -ErrorAction Stop
            Assert-Lab -Condition ($html -match '<html\b' -and $html -match 'Default Domain Policy' -and $html -match 'Default Domain Controllers Policy') -Message 'The HTML report omitted default Group Policy objects.'
        }
        finally { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction Stop } }
    }

    Skip-LabCheck -Command 'Move-FsmoRole' -Reason 'The lab keeps all five roles on DC01.'
    Skip-LabCheck -Command 'Invoke-FsmoSeizure' -Reason 'Both controllers are online. Role seizure is excluded.'
    Skip-LabCheck -Command 'Reset-KerberosKey' -Reason 'Rotating KRBTGT is excluded from integration checks.'
    Skip-LabCheck -Command 'Test-DirectoryDatabase' -Reason 'This operation would stop Active Directory on DC01.'
    Skip-LabCheck -Command 'Update-DirectorySchema' -Reason 'This disposable forest needs no schema upgrade.'
}
