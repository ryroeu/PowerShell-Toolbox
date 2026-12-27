#Requires -Version 7.4
# Validate the standalone audit reports against known lab state in a new guest process.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or $LabId -cnotmatch '^[a-f0-9]{12}$') {
        throw 'Directory audit checks require the disposable toolbox.test lab on DC01.'
    }

    $server = 'DC01.toolbox.test'
    $domainDn = 'DC=toolbox,DC=test'
    $root = Get-ADRootDSE -Server 'localhost'
    $forest = Get-ADForest -Server 'localhost'
    $created = (Get-ADObject -Server 'localhost' -Identity $domainDn -Properties whenCreated).whenCreated
    $controllers = @(Get-ADDomainController -Server 'localhost' -Filter *)
    if ($root.dnsHostName -ne $server -or $root.defaultNamingContext -ne $domainDn -or $root.rootDomainNamingContext -ne $domainDn -or
        $root.configurationNamingContext -ne "CN=Configuration,$domainDn" -or $forest.Name -ne $DomainName -or
        @($forest.Domains).Count -ne 1 -or $DomainName -notin $forest.Domains -or
        $controllers.Count -ne 2 -or $server -notin $controllers.HostName -or 'DC02.toolbox.test' -notin $controllers.HostName -or
        -not $created -or $created -lt (Get-Date).AddDays(-2) -or $created -gt (Get-Date).AddMinutes(5)) {
        throw 'Refusing directory audits outside the fresh, single-domain lab forest.'
    }
    $addresses = @(Resolve-DnsName -Name $server -Type A -DnsOnly | Where-Object Type -EQ A | ForEach-Object IPAddress)
    if ($addresses.Count -ne 1 -or $addresses[0] -ne '10.77.0.4' -or '10.77.0.4' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'DC01 must resolve to the local lab address.'
    }

    Invoke-LabCheck -Command 'Security/ADPrivilegedAudit.ps1' -Detail 'Checked the administrative account created by lab setup.' -Test {
        $operator = Get-ADUser -Identity 'suiteadmin' -Server $server
        $rows = @(Invoke-SnippetFile -Path 'Security/ADPrivilegedAudit.ps1' -Parameters @{ Server = $server } | Where-Object {
            $_.Finding -eq 'PrivilegedMember' -and $_.DistinguishedName -eq $operator.DistinguishedName
        })
        Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].Privileged -and $rows[0].Enabled -and $rows[0].Type -eq 'user') -Message 'The lab administrator was not reported exactly once as enabled and privileged.'
        Assert-Lab -Condition ($rows[0].Account -eq $operator.SamAccountName -and 'Domain Admins' -in ($rows[0].Detail -split ', ')) -Message 'The lab administrator membership did not match setup.'
    }

    Invoke-LabCheck -Command 'Security/ADKerberosRC4Audit.ps1' -Detail 'Compared directory reporting for the two lab controllers with their recorded settings. No event log collection.' -Test {
        $rows = @(Invoke-SnippetFile -Path 'Security/ADKerberosRC4Audit.ps1' -Parameters @{ Server = $server })
        foreach ($name in 'DC01', 'DC02') {
            $machine = Get-ADComputer -Identity $name -Server $server -Properties 'msDS-SupportedEncryptionTypes'
            $flags = [int]$machine.'msDS-SupportedEncryptionTypes'
            $reported = @($rows | Where-Object { $_.Account -eq $machine.SamAccountName -and $_.Finding -in 'RC4Allowed', 'RC4Only' })
            Assert-Lab -Condition ($reported.Count -eq [int][bool]($flags -band 4)) -Message 'The controller report disagrees with the directory setting.'
            if ($reported.Count) {
                Assert-Lab -Condition ($reported[0].Source -eq 'Directory' -and $reported[0].Type -eq 'computer' -and $reported[0].Detail -eq ('msDS-SupportedEncryptionTypes is 0x{0:X}' -f $flags)) -Message 'Incorrect controller report metadata.'
            }
        }
    }

    Invoke-LabCheck -Command 'Security/LAPSCoverage.ps1' -Detail 'Checked the unmanaged lab machines and the opt-in controller filter. No password values are read.' -Test {
        $members = @(Invoke-SnippetFile -Path 'Security/LAPSCoverage.ps1' -Parameters @{ Server = $server; SearchBase = $domainDn })
        $all = @(Invoke-SnippetFile -Path 'Security/LAPSCoverage.ps1' -Parameters @{ Server = $server; SearchBase = $domainDn; IncludeDomainControllers = $true })
        Assert-Lab -Condition ($members.Count -eq 1 -and $members[0].ComputerName -eq 'SRV01' -and $all.Count -eq 3) -Message 'The lab member and domain controller filters returned unexpected machines.'
        foreach ($name in 'DC01', 'DC02', 'SRV01') {
            $row = @($all | Where-Object ComputerName -EQ $name)
            Assert-Lab -Condition ($row.Count -eq 1 -and $row[0].Status -eq 'NotManaged' -and -not $row[0].PasswordExpires -and -not $row[0].Source) -Message 'Unexpected LAPS status for a fresh lab machine.'
        }
    }

    # A missing CA affects only this check. Do not configure AD CS or enroll another certificate.
    $caName = "Toolbox-$LabId-CA"
    $ca = @(Get-ADObject -Server $server -SearchBase $root.configurationNamingContext -LDAPFilter "(&(objectClass=pKIEnrollmentService)(cn=$caName))" -Properties dNSHostName, certificateTemplates)
    if ($ca.Count -ne 1 -or $ca[0].dNSHostName -ne "SRV01.$DomainName" -or 'WebServer' -notin $ca[0].certificateTemplates) {
        Skip-LabCheck -Command 'Security/ADCSTemplateAudit.ps1' -Reason 'The disposable SRV01 CA has not published the WebServer template on DC01.'
    }
    else {
        Invoke-LabCheck -Command 'Security/ADCSTemplateAudit.ps1' -Detail 'Verified the default WebServer template and its publishing lab CA in the full report.' -Test {
            $rows = @(Invoke-SnippetFile -Path 'Security/ADCSTemplateAudit.ps1' -Parameters @{ Server = $server; All = $true } | Where-Object Template -EQ 'WebServer')
            Assert-Lab -Condition ($rows.Count -eq 1 -and $caName -in $rows[0].PublishedBy) -Message 'The WebServer template was missing or attributed to the wrong lab CA.'
            Assert-Lab -Condition ($rows[0].SchemaVersion -eq 1 -and $rows[0].SuppliesSubject -and $rows[0].AllowsSignIn -eq $false) -Message 'The default WebServer template properties were incorrect.'
        }
    }
}
