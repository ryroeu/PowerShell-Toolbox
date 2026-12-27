#Requires -Version 7.4
# Original stand-alone files only. Several use the current AD provider and do not accept -Server.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $LabId -cnotmatch '^[0-9a-f]{12}$' -or $DomainName -ne 'toolbox.test') {
        throw 'Directory snippets require the disposable toolbox.test lab on DC01.'
    }

    $primary = 'DC01.toolbox.test'
    $secondary = 'DC02.toolbox.test'
    $domainDn = 'DC=toolbox,DC=test'
    $local = Get-ADRootDSE -Server 'localhost'
    $forest = Get-ADForest -Server 'localhost'
    $created = (Get-ADObject -Server 'localhost' -Identity $domainDn -Properties whenCreated).whenCreated
    $controllers = @(Get-ADDomainController -Server 'localhost' -Filter *)
    if ($local.dnsHostName -ne $primary -or $local.defaultNamingContext -ne $domainDn -or $local.rootDomainNamingContext -ne $domainDn -or
        $forest.Name -ne $DomainName -or @($forest.Domains).Count -ne 1 -or $DomainName -notin $forest.Domains -or
        $controllers.Count -ne 2 -or $primary -notin $controllers.HostName -or $secondary -notin $controllers.HostName -or
        -not $created -or $created -lt (Get-Date).AddDays(-2) -or $created -gt (Get-Date).AddMinutes(5)) {
        throw 'Refusing snippets outside the fresh, single-domain lab forest.'
    }
    $expectedAddresses = @{ $primary = '10.77.0.4'; $secondary = '10.77.0.5' }
    if ($expectedAddresses[$primary] -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) { throw 'Unexpected DC01 address.' }
    foreach ($name in $expectedAddresses.Keys) {
        $addresses = @(Resolve-DnsName -Name $name -Type A -DnsOnly | Where-Object Type -EQ A | ForEach-Object IPAddress)
        if ($addresses.Count -ne 1 -or $addresses[0] -ne $expectedAddresses[$name]) { throw 'Unexpected lab DNS result.' }
    }
    $defaultDse = Get-ADRootDSE
    $adServer = $defaultDse.dnsHostName
    if ($adServer -notin $expectedAddresses.Keys -or $defaultDse.defaultNamingContext -ne $domainDn -or
        $defaultDse.rootDomainNamingContext -ne $domainDn -or (Get-ADDomain).PDCEmulator -ne $primary) {
        throw 'The default Active Directory connection must use the disposable lab.'
    }

    Skip-LabCheck -Command 'ActiveDirectory/ADDCPromote.ps1' -Reason 'Both controllers are already promoted.'
    Skip-LabCheck -Command 'ActiveDirectory/ADDCPromoteIFM.ps1' -Reason 'No new controller or installation media.'
    Skip-LabCheck -Command 'ActiveDirectory/ADEnableRecycle.ps1' -Reason 'Forest-wide activation belongs to the toolbox suite and cannot be undone.'
    Skip-LabCheck -Command 'ActiveDirectory/ADForestPrep.ps1' -Reason 'Schema preparation is outside this lab.'
    Skip-LabCheck -Command 'ActiveDirectory/ADIntegrityCheck.ps1' -Reason 'Would stop directory services.'
    Skip-LabCheck -Command 'ActiveDirectory/ADIntegrityCheckFix.ps1' -Reason 'Would stop services and repair the database.'
    Skip-LabCheck -Command 'ActiveDirectory/ADMTCleanup.ps1' -Reason 'Migration agent cleanup is excluded.'
    Skip-LabCheck -Command 'ActiveDirectory/ADMTKeyCreate.ps1' -Reason 'No migration or key export.'
    Skip-LabCheck -Command 'ActiveDirectory/ADMTPortCheck.ps1' -Reason 'No migration environment.'
    Skip-LabCheck -Command 'ActiveDirectory/ADMTServerPrep.ps1' -Reason 'No migration server.'
    Skip-LabCheck -Command 'ActiveDirectory/ADResetKRBTGT.ps1' -Reason 'Domain key rotation is excluded.'
    Skip-LabCheck -Command 'ActiveDirectory/ADTestCredentials.ps1' -Reason 'No credential validation.'
    Skip-LabCheck -Command 'ActiveDirectory/Add2Domain.ps1' -Reason 'DC01 already hosts the domain.'
    Skip-LabCheck -Command 'ActiveDirectory/Add2Workgroup.ps1' -Reason 'DC01 must remain in the domain.'
    Skip-LabCheck -Command 'ActiveDirectory/FSMOMoveRoles.ps1' -Reason 'All roles stay on DC01.'
    Skip-LabCheck -Command 'ActiveDirectory/FSMOSeizeRoles.ps1' -Reason 'Both controllers are healthy. No seizure.'
    Skip-LabCheck -Command 'ActiveDirectory/GPOFolderRedirectFix.ps1' -Reason 'No machine policy refresh or registry changes.'
    Skip-LabCheck -Command 'ActiveDirectory/Move2NewDomain.ps1' -Reason 'The lab has one domain.'
    Skip-LabCheck -Command 'ActiveDirectory/TestADCredenials.ps1' -Reason 'No remote credential validation.'

    Invoke-LabCheck -Command 'ActiveDirectory/GetDomainController.ps1' -Test {
        $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/GetDomainController.ps1' -Parameters @{ DomainName = $DomainName })
        $pdc = Invoke-SnippetFile -Path 'ActiveDirectory/GetDomainController.ps1' -Parameters @{ DomainName = $DomainName; PDCEmulatorOnly = $true }
        Assert-Lab -Condition ($rows.Count -eq 2 -and $primary -in $rows.HostName -and $secondary -in $rows.HostName -and $pdc -eq $primary) -Message 'The controller list or PDC is incorrect.'
    }
    Invoke-LabCheck -Command 'ActiveDirectory/FSMOGetRoles.ps1' -Test {
        $roles = Invoke-SnippetFile -Path 'ActiveDirectory/FSMOGetRoles.ps1' -Parameters @{ Domain = $DomainName; Forest = $DomainName }
        foreach ($role in 'PDCEmulator', 'RIDMaster', 'InfrastructureMaster', 'SchemaMaster', 'DomainNamingMaster') {
            Assert-Lab -Condition ($roles.$role -eq $primary) -Message "Incorrect owner of $role."
        }
    }
    Invoke-LabCheck -Command 'ActiveDirectory/ADDCReplicationStatus.ps1' -Detail 'Read domain replication metadata without forcing synchronization.' -Test {
        $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADDCReplicationStatus.ps1' -Parameters @{ Target = $DomainName } | Where-Object Partition -EQ $domainDn)
        foreach ($name in $expectedAddresses.Keys) {
            $link = @($rows | Where-Object Server -EQ $name)
            Assert-Lab -Condition ($link.Count -eq 1 -and $link[0].LastReplicationSuccess -and $link[0].LastReplicationResult -eq 0 -and $link[0].ConsecutiveReplicationFailures -eq 0) -Message 'Expected a healthy inbound replication link on each controller.'
        }
    }
    Invoke-LabCheck -Command 'ActiveDirectory/ADRepAdminCmd.ps1' -Detail 'Read the inbound replication report on DC01.' -Test {
        $report = (Invoke-SnippetFile -Path 'ActiveDirectory/ADRepAdminCmd.ps1' -Parameters @{ Operation = 'ShowRepl'; DomainController = $primary }) -join [Environment]::NewLine
        Assert-Lab -Condition ($report -match 'DC02' -and $report.Contains($domainDn, [StringComparison]::OrdinalIgnoreCase)) -Message 'Repadmin did not identify DC02 and the domain partition.'
    }
    Invoke-LabCheck -Command 'ActiveDirectory/ADPasswordPolicy.ps1' -Detail 'Invalid password age preflight only. No policy change.' -Test {
        $rejected = $false
        try {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADPasswordPolicy.ps1' -Parameters @{
                DomainName = 'invalid.example.invalid'; MinPasswordAge = [timespan]::FromDays(2); MaxPasswordAge = [timespan]::FromDays(1)
            }
        }
        catch {
            if ($_.Exception.Message -notlike '*-MaxPasswordAge must be longer than -MinPasswordAge*') { throw }
            $rejected = $true
        }
        Assert-Lab -Condition $rejected -Message 'The invalid password age combination did not fail validation.'
    }

    $nonce = [guid]::NewGuid().ToString('N')
    $tag = "S$LabId$($nonce.Substring(0, 4))"
    $marker = "Snippets-$LabId-$nonce"
    $mail = "$tag@$DomainName"
    $labOu = $null
    $scratch = [IO.Directory]::CreateTempSubdirectory("Snippets-$tag-")
    $cleanupFailures = [Collections.Generic.List[string]]::new()
    try {
        Invoke-LabCheck -Command 'ActiveDirectory/GPOExportReport2HTML.ps1' -Test {
            $outputFile = Join-Path $scratch.FullName 'GPO.html'
            $file = Invoke-SnippetFile -Path 'ActiveDirectory/GPOExportReport2HTML.ps1' -Parameters @{ All = $true; Domain = $DomainName; Server = $primary; Path = $outputFile }
            $html = Get-Content -LiteralPath $outputFile -Raw
            Assert-Lab -Condition ($file.FullName -eq $outputFile -and $html -match '<html\b' -and $html -match 'Default Domain Policy' -and $html -match 'Default Domain Controllers Policy') -Message 'HTML export did not include both default policies.'
        }

        $labOu = New-ADOrganizationalUnit -Name $marker -Path $domainDn -Description $marker -Server $adServer -ProtectedFromAccidentalDeletion:$false -PassThru
        $base = $labOu.DistinguishedName
        if ($base -ne "OU=$marker,$domainDn") { throw 'The fixture OU is not in the lab domain.' }
        $units = @{}
        foreach ($unitName in 'Move', 'Delete', 'Archive', 'Empty') {
            $units[$unitName] = New-ADOrganizationalUnit -Name $unitName -Path $base -Description $marker -Server $adServer -ProtectedFromAccidentalDeletion:($unitName -eq 'Empty') -PassThru
        }
        # The move and removal snippets each get a dedicated one-user search base.
        $users = @{}
        foreach ($key in 'A', 'B', 'M', 'D', 'X') {
            $container = switch ($key) {
                'M' { $units.Move.DistinguishedName }
                'D' { $units.Delete.DistinguishedName }
                default { $base }
            }
            $userName = "$tag$key"
            $users[$key] = New-ADUser -Name $userName -SamAccountName $userName -DisplayName $userName -Path $container -Description $marker -Enabled:$false -Server $adServer -PassThru
        }
        $source = $users.A
        $destination = $users.B
        Set-ADUser -Identity $source.ObjectGUID -EmailAddress $mail -AccountExpirationDate (Get-Date).AddDays(2) -Server $adServer
        Set-ADUser -Identity $destination.ObjectGUID -EmailAddress $mail -PasswordNeverExpires:$true -Server $adServer
        $group = New-ADGroup -Name "${tag}G" -SamAccountName "${tag}G" -GroupScope Global -GroupCategory Security -Path $base -Description $marker -Server $adServer -PassThru
        $outer = New-ADGroup -Name "${tag}N" -SamAccountName "${tag}N" -GroupScope Global -GroupCategory Security -Path $base -Description $marker -Server $adServer -PassThru
        Add-ADGroupMember -Identity $group.ObjectGUID -Members $source -Server $adServer
        Add-ADGroupMember -Identity $outer.ObjectGUID -Members $group -Server $adServer

        Invoke-LabCheck -Command 'ActiveDirectory/ADUsersGet.ps1' -Test {
            $csv = Join-Path $scratch.FullName 'users.csv'
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADUsersGet.ps1' -Parameters @{ SearchBase = $base; OutputPath = $csv })
            $saved = @(Import-Csv -LiteralPath $csv)
            $member = @($saved | Where-Object SamAccountName -EQ $source.SamAccountName)
            Assert-Lab -Condition ($rows.Count -eq 5 -and $saved.Count -eq 5 -and $member.Count -eq 1 -and $member[0].MemberOf -eq $group.DistinguishedName) -Message 'CSV missing the five users or group membership.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADDisabledAccounts.ps1' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADDisabledAccounts.ps1' -Parameters @{ SearchBase = $base })
            Assert-Lab -Condition ($rows.Count -eq 5 -and -not (Compare-Object $users.Values.SamAccountName $rows.SamAccountName)) -Message 'Expected only the five disabled fixture accounts.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADUsersExpiring.ps1' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADUsersExpiring.ps1' -Parameters @{ SearchBase = $base; TimeSpan = [timespan]::FromDays(5) })
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].DistinguishedName -eq $source.DistinguishedName -and $rows[0].AccountExpirationDate -gt (Get-Date)) -Message 'Did not find the account that expires in two days.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADInactiveAccounts.ps1' -Detail 'Compared never-used synthetic users to the native inactivity report.' -Test {
            $expected = @(Search-ADAccount -UsersOnly -AccountInactive -SearchBase $base -TimeSpan ([timespan]::FromDays(30)) -Server $adServer)
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADInactiveAccounts.ps1' -Parameters @{ SearchBase = $base; InactiveDays = 30 })
            Assert-Lab -Condition ($rows.Count -eq $expected.Count -and -not @($rows | Where-Object { $_.DistinguishedName -notin $expected.DistinguishedName -or $_.LastLogonDate }).Count) -Message 'Inactivity report disagrees with the fixture users.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADExpiredPasswords.ps1' -Test {
            $expected = @(Search-ADAccount -UsersOnly -PasswordExpired -SearchBase $base -Server $adServer)
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADExpiredPasswords.ps1' -Parameters @{ SearchBase = $base })
            Assert-Lab -Condition ($rows.Count -eq $expected.Count -and -not @($rows | Where-Object { $_.SamAccountName -notin $expected.SamAccountName -or $_.PasswordNeverExpires }).Count) -Message 'Expired password accounts differ from the directory.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADUsersPasswordExpired.ps1' -Test {
            $expected = @(Search-ADAccount -UsersOnly -PasswordExpired -SearchBase $base -Server $adServer)
            $csv = Join-Path $scratch.FullName 'expired.csv'
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADUsersPasswordExpired.ps1' -Parameters @{ SearchBase = $base; OutputPath = $csv })
            $saved = @(Import-Csv -LiteralPath $csv)
            Assert-Lab -Condition ($rows.Count -eq $expected.Count -and $saved.Count -eq $expected.Count -and -not @($saved | Where-Object DistinguishedName -NotIn $expected.DistinguishedName).Count) -Message 'Expired password CSV does not match the OU.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADLockedAccounts.ps1' -Detail 'Negative case only. No lockout induced.' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADLockedAccounts.ps1' -Parameters @{ SearchBase = $base })
            Assert-Lab -Condition ($rows.Count -eq 0) -Message 'A new disabled account was listed as locked.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADLockoutSource.ps1' -Detail 'Checked for no matching events for an unused disabled account.' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADLockoutSource.ps1' -Parameters @{ Identity = $source.SamAccountName; Domain = $primary; Hours = 1 })
            Assert-Lab -Condition ($rows.Count -eq 0) -Message 'Unexpected lockout event for a disabled fixture.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADUsersUnlock.ps1' -Detail 'Report only. No locked fixtures or sign-in attempts.' -Test {
            $csv = Join-Path $scratch.FullName 'locked.csv'
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADUsersUnlock.ps1' -Parameters @{ SearchBase = $base; ExportPath = $csv })
            Assert-Lab -Condition ($rows.Count -eq 0 -and (Test-Path -LiteralPath $csv) -and @(Import-Csv -LiteralPath $csv).Count -eq 0) -Message 'Expected an empty lockout export.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADDuplicateValues.ps1' -Test {
            # The snippet searches by domain, so allow both controllers time to receive the new mail values.
            $deadline = [datetime]::UtcNow.AddMinutes(1)
            do {
                $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADDuplicateValues.ps1' -Parameters @{ Address = $mail })
                if ($rows.Count -eq 2) { break }
                Start-Sleep -Seconds 3
            } while ([datetime]::UtcNow -lt $deadline)
            Assert-Lab -Condition ($rows.Count -eq 2 -and $source.DistinguishedName -in $rows.DistinguishedName -and $destination.DistinguishedName -in $rows.DistinguishedName) -Message 'The two duplicate fixture addresses were not found.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADNeverExpirePasswords.ps1' -Test {
            $candidate = @(Search-ADAccount -UsersOnly -PasswordNeverExpires -SearchBase $base -Server $adServer)
            Assert-Lab -Condition ($candidate.Count -eq 1 -and $candidate[0].ObjectGUID -eq $destination.ObjectGUID) -Message 'Unexpected expiration flag candidates.'
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADNeverExpirePasswords.ps1' -Parameters @{ SearchBase = $base; DisableNeverExpire = $true })
            $actual = Get-ADUser -Identity $destination.ObjectGUID -Properties PasswordNeverExpires -Server $adServer
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].PasswordNeverExpires -and $rows[0].DistinguishedName -eq $destination.DistinguishedName -and $actual.PasswordNeverExpires -eq $false) -Message 'Expiration flag report or update is incorrect.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADPasswordReset.ps1' -Detail 'Generated a password for one disabled fixture and disposed of the secure result.' -Test {
            $account = Get-ADUser -Identity $source.ObjectGUID -Properties Description -Server $adServer
            Assert-Lab -Condition ($account.Description -eq $marker -and $account.Enabled -eq $false -and $account.DistinguishedName -eq $source.DistinguishedName) -Message 'Unexpected reset target.'
            $reset = Invoke-SnippetFile -Path 'ActiveDirectory/ADPasswordReset.ps1' -Parameters @{ UserName = $source.DistinguishedName; GeneratedPasswordLength = 24; ChangePasswordAtLogon = $false }
            try {
                $actual = Get-ADUser -Identity $source.ObjectGUID -Properties PasswordLastSet -Server $adServer
                Assert-Lab -Condition ($reset.PasswordReset -and $reset.GeneratedPassword -is [securestring] -and $reset.GeneratedPassword.Length -eq 24 -and -not $reset.LogonFlagError -and $actual.PasswordLastSet -and -not $actual.Enabled) -Message 'Reset result or disabled account state is incorrect.'
            }
            finally { if ($reset.GeneratedPassword -is [securestring]) { $reset.GeneratedPassword.Dispose() } }
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADHomeFolderUpdate.ps1' -Test {
            $homeRoot = "\\DC01\$tag"
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADHomeFolderUpdate.ps1' -Parameters @{ Identity = $source.DistinguishedName; HomeDirectoryRoot = $homeRoot; HomeDrive = 'H:' }
            $actual = Get-ADUser -Identity $source.ObjectGUID -Properties HomeDrive, HomeDirectory -Server $adServer
            Assert-Lab -Condition ($actual.HomeDrive -eq 'H:' -and $actual.HomeDirectory -eq "$homeRoot\$($source.SamAccountName)") -Message 'User home drive or folder is incorrect.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADGroupMembership.ps1' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADGroupMembership.ps1' -Parameters @{ Group = $outer.DistinguishedName; Server = $adServer })
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].GroupName -eq $outer.Name -and $rows[0].DistinguishedName -eq $source.DistinguishedName) -Message 'The nested group did not resolve to the fixture user.'
        }

        $acl = Get-Acl -LiteralPath $scratch.FullName
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($group.SID, 'Read', 'Allow'))
        Set-Acl -LiteralPath $scratch.FullName -AclObject $acl
        Invoke-LabCheck -Command 'ActiveDirectory/ADGroupPermissions.ps1' -Detail 'Verified an explicit filesystem rule for a synthetic group.' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADGroupPermissions.ps1' -Parameters @{ Path = $scratch.FullName })
            $rule = @($rows | Where-Object { $_.IdentityReference.Value -eq "TOOLBOX\$($group.Name)" })
            Assert-Lab -Condition ($rule.Count -eq 1 -and $rule[0].TargetType -eq 'FileSystemPath' -and $rule[0].AccessControlType -eq 'Allow' -and -not $rule[0].IsInherited) -Message 'The explicit test ACL entry is missing.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADUserGroupInfo.ps1' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADUserGroupInfo.ps1' -Parameters @{ Path = $scratch.FullName } | Where-Object MembershipSource -EQ $group.SamAccountName)
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].MemberName -eq $source.SamAccountName -and $rows[0].MemberEnabled -eq $false -and $rows[0].AccessControlType -eq 'Allow') -Message 'The ACL group did not expand to its disabled member.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADUserMembershipCopy.ps1' -Test {
            $before = @(Get-ADGroupMember -Identity $group.ObjectGUID -Server $adServer)
            Assert-Lab -Condition ($before.Count -eq 1 -and $before[0].ObjectGUID -eq $source.ObjectGUID) -Message 'Unexpected membership before copying.'
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADUserMembershipCopy.ps1' -Parameters @{ SourceUser = $source.DistinguishedName; DestinationUser = $destination.DistinguishedName; Server = $adServer }
            $after = @(Get-ADGroupMember -Identity $group.ObjectGUID -Server $adServer)
            Assert-Lab -Condition ($after.Count -eq 2 -and $destination.ObjectGUID -in $after.ObjectGUID) -Message 'The second disabled fixture did not join the group.'
        }

        Invoke-LabCheck -Command 'ActiveDirectory/ADOUCreate.ps1' -Test {
            $createdOu = Invoke-SnippetFile -Path 'ActiveDirectory/ADOUCreate.ps1' -Parameters @{ Name = 'Created'; Path = $base; Description = $marker }
            $actual = Get-ADOrganizationalUnit -Identity "OU=Created,$base" -Server $adServer -Properties ProtectedFromAccidentalDeletion
            Assert-Lab -Condition ($createdOu.ObjectGUID -eq $actual.ObjectGUID -and $actual.ProtectedFromAccidentalDeletion) -Message 'The created OU was missing or unprotected.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADOUDelete.ps1' -Detail 'Removed a protected, empty fixture OU without recursion.' -Test {
            # This snippet discovers a writable controller itself. Wait for the empty OU on that controller.
            $writable = (Get-ADDomainController -Discover -Writable).HostName | Select-Object -First 1
            Assert-Lab -Condition ($writable -in $expectedAddresses.Keys) -Message 'Unexpected writable controller.'
            $deadline = [datetime]::UtcNow.AddMinutes(1)
            do {
                $ready = Get-ADOrganizationalUnit -Server $writable -SearchBase $domainDn -LDAPFilter "(&(ou=Empty)(description=$marker))"
                if ($ready.ObjectGUID -eq $units.Empty.ObjectGUID) { break }
                Start-Sleep -Seconds 3
            } while ([datetime]::UtcNow -lt $deadline)
            Assert-Lab -Condition ($ready.ObjectGUID -eq $units.Empty.ObjectGUID -and $ready.DistinguishedName -eq "OU=Empty,$base") -Message 'The protected fixture is unavailable.'
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADOUDelete.ps1' -Parameters @{ Identity = $ready.DistinguishedName }
            $remaining = @(Get-ADOrganizationalUnit -Server $writable -SearchBase $base -Filter "Name -eq 'Empty'")
            Assert-Lab -Condition ($remaining.Count -eq 0) -Message 'The empty test OU remains.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/Move2NewOU.ps1' -Test {
            $archive = $units.Archive.DistinguishedName
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/Move2NewOU.ps1' -Parameters @{ Identity = $outer.DistinguishedName; TargetPath = $archive; Server = $adServer }
            $actual = Get-ADGroup -Identity $outer.ObjectGUID -Server $adServer
            Assert-Lab -Condition ($actual.DistinguishedName -eq "CN=$($outer.Name),$archive") -Message 'The original group did not arrive in the archive OU.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADUsersMove.ps1' -Detail 'Moved one disabled user between isolated test OUs.' -Test {
            $searchBase = $units.Move.DistinguishedName
            $archive = $units.Archive.DistinguishedName
            $before = @(Get-ADUser -SearchBase $searchBase -Filter * -Server $adServer)
            Assert-Lab -Condition ($searchBase -eq "OU=Move,$base" -and $before.Count -eq 1 -and $before[0].ObjectGUID -eq $users.M.ObjectGUID) -Message 'Unexpected move candidates.'
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADUsersMove.ps1' -Parameters @{
                SearchBase = $searchBase; InactiveTargetPath = $archive; ExpiredTargetPath = $archive; DisabledTargetPath = $archive; Move = $true
            })
            $actual = Get-ADUser -Identity $users.M.ObjectGUID -Server $adServer
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].Category -eq 'Disabled' -and $actual.DistinguishedName -eq "CN=$($users.M.Name),$archive") -Message 'The disabled account was not classified or moved correctly.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADUsersRemove.ps1' -Detail 'Previewed then deleted one disabled account in a separate OU.' -Test {
            $searchBase = $units.Delete.DistinguishedName
            $before = @(Get-ADUser -SearchBase $searchBase -Filter * -Server $adServer)
            Assert-Lab -Condition ($searchBase -eq "OU=Delete,$base" -and $before.Count -eq 1 -and $before[0].ObjectGUID -eq $users.D.ObjectGUID) -Message 'Unexpected deletion candidates.'
            $preview = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADUsersRemove.ps1' -Parameters @{ SearchBase = $searchBase; Disabled = $true })
            Assert-Lab -Condition ($preview.Count -eq 1 -and $preview[0].DistinguishedName -eq $users.D.DistinguishedName) -Message 'Removal preview selected an unexpected user.'
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADUsersRemove.ps1' -Parameters @{ SearchBase = $searchBase; Disabled = $true; Remove = $true })
            $after = @(Get-ADUser -SearchBase $searchBase -Filter * -Server $adServer)
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].DistinguishedName -eq $users.D.DistinguishedName -and $after.Count -eq 0) -Message 'Removal did not match the preview.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADUsersRemovePlusMailbox.ps1' -Detail 'Removed synthetic home and profile files only. No Exchange or account removal.' -Test {
            $homePath = Join-Path $scratch.FullName $users.X.SamAccountName
            $profilePath = Join-Path $scratch.FullName "$($users.X.SamAccountName).xml"
            $null = New-Item -ItemType Directory -Path $homePath
            Set-Content -LiteralPath (Join-Path $homePath 'fixture.txt') -Value $tag
            Set-Content -LiteralPath $profilePath -Value '<fixture/>'
            $result = Invoke-SnippetFile -Path 'ActiveDirectory/ADUsersRemovePlusMailbox.ps1' -Parameters @{ Identity = $users.X.DistinguishedName; UserDataRoot = $scratch.FullName; ProfileScriptRoot = $scratch.FullName } 6>$null
            $actual = Get-ADUser -Identity $users.X.ObjectGUID -Server $adServer
            Assert-Lab -Condition ($result.CompletedSteps.Count -eq 2 -and -not $result.MailboxRequested -and -not $result.RemovalRequested -and -not $actual.Enabled) -Message 'Unexpected account or mailbox action.'
            Assert-Lab -Condition (-not (Test-Path -LiteralPath $homePath) -and -not (Test-Path -LiteralPath $profilePath)) -Message 'Synthetic profile or home files remain.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADDeletedObjects.ps1' -Detail 'Read one deleted fixture group by GUID. Restore only if Recycle Bin is enabled.' -Test {
            $trash = New-ADGroup -Name "${tag}R" -SamAccountName "${tag}R" -GroupScope Global -Path $base -Description $marker -Server $adServer -PassThru
            Remove-ADGroup -Identity $trash.ObjectGUID -Server $adServer -Confirm:$false
            $rows = @(Invoke-SnippetFile -Path 'ActiveDirectory/ADDeletedObjects.ps1' -Parameters @{ Identity = [string]$trash.ObjectGUID })
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].ObjectClass -eq 'group' -and $rows[0].LastKnownParent -eq $base) -Message 'The deleted fixture group was not reported.'
            if ((Get-ADOptionalFeature -Server $adServer -Identity 'Recycle Bin Feature').EnabledScopes.Count) {
                $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADDeletedObjects.ps1' -Parameters @{ Identity = [string]$trash.ObjectGUID; Restore = $true }
                $restored = Get-ADGroup -Identity $trash.ObjectGUID -Server $adServer
                Assert-Lab -Condition ($restored.DistinguishedName -eq $trash.DistinguishedName) -Message 'Group identity or parent changed after restoration.'
            }
        }
    }
    finally {
        try { Remove-Item -LiteralPath $scratch.FullName -Recurse -Force }
        catch { $cleanupFailures.Add('temporary folder') }
        if ($labOu) {
            # Never recursively delete an OU. Only remove marked objects in this run's subtree, children first.
            $owned = Get-ADObject -SearchBase $labOu.DistinguishedName -LDAPFilter "(description=$marker)" -Server $adServer -Properties ProtectedFromAccidentalDeletion |
                Sort-Object { $_.DistinguishedName.Length } -Descending
            foreach ($item in $owned) {
                try {
                    if ($item.ProtectedFromAccidentalDeletion) {
                        Set-ADObject -Identity $item.ObjectGUID -ProtectedFromAccidentalDeletion $false -Server $adServer -Confirm:$false
                    }
                    Remove-ADObject -Identity $item.ObjectGUID -Server $adServer -Confirm:$false
                }
                catch { $cleanupFailures.Add($item.ObjectClass) }
            }
        }
    }

    # Keep topology checks away from the default link and from every site that hosts a controller.
    $siteA = "$tag-A"
    $siteB = "$tag-B"
    $siteC = "$tag-C"
    $siteD = "$tag-D"
    $renamed = "$tag-New"
    $linkName = "$tag-Link"
    $prefix = '2001:db8:{0:x}:{1:x}' -f (Get-Random -Minimum 1 -Maximum 65536), (Get-Random -Minimum 1 -Maximum 65536)
    $subnetName = "${prefix}:1::/80"
    $secondSubnet = "${prefix}:2::/80"
    $updated = "$marker-Updated"
    try {
        $siteOne = New-ADReplicationSite -Name $siteA -Description $marker -Server $adServer -ProtectedFromAccidentalDeletion:$false -PassThru
        $siteTwo = New-ADReplicationSite -Name $siteB -Description $marker -Server $adServer -ProtectedFromAccidentalDeletion:$false -PassThru
        $renameFixture = New-ADReplicationSite -Name $siteC -Description $marker -Server $adServer -ProtectedFromAccidentalDeletion:$false -PassThru
        New-ADReplicationSiteLink -Name $linkName -SitesIncluded $siteA, $siteB -Description $marker -Cost 150 -ReplicationFrequencyInMinutes 180 -Server $adServer

        Invoke-LabCheck -Command 'ActiveDirectory/ADSiteCreate.ps1' -Test {
            $createdSite = Invoke-SnippetFile -Path 'ActiveDirectory/ADSiteCreate.ps1' -Parameters @{ Name = $siteD; Description = $marker; Server = $adServer }
            $actual = Get-ADReplicationSite -Identity $siteD -Properties Description -Server $adServer
            Assert-Lab -Condition ($actual.ObjectGUID -eq $createdSite.ObjectGUID -and $actual.Description -eq $marker) -Message 'The new site identity or description did not match.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADSiteDescription.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADSiteDescription.ps1' -Parameters @{ Identity = $siteA; Description = $updated; Server = $adServer }
            $actual = Get-ADReplicationSite -Identity $siteA -Properties Description -Server $adServer
            Assert-Lab -Condition ($actual.ObjectGUID -eq $siteOne.ObjectGUID -and $actual.Description -eq $updated) -Message 'The site description did not persist.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADSiteLocation.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADSiteLocation.ps1' -Parameters @{ Identity = $siteB; Location = 'Lab/East'; Server = $adServer }
            $actual = Get-ADReplicationSite -Identity $siteB -Properties Location -Server $adServer
            Assert-Lab -Condition ($actual.ObjectGUID -eq $siteTwo.ObjectGUID -and $actual.Location -eq 'Lab/East') -Message 'The site location did not persist.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADSiteRename.ps1' -Test {
            $result = Invoke-SnippetFile -Path 'ActiveDirectory/ADSiteRename.ps1' -Parameters @{ Identity = $siteC; NewName = $renamed; Server = $adServer; PassThru = $true }
            $actual = Get-ADReplicationSite -Identity $renamed -Server $adServer
            Assert-Lab -Condition ($actual.ObjectGUID -eq $renameFixture.ObjectGUID -and $result.Name -eq $renamed) -Message 'The renamed site did not keep its original GUID.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADSiteLinkCost.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADSiteLinkCost.ps1' -Parameters @{ Identity = $linkName; Cost = 125 }
            $actual = Get-ADReplicationSiteLink -Identity $linkName -Server $adServer
            Assert-Lab -Condition ($actual.Cost -eq 125) -Message 'The temporary link cost did not change.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADSiteLinkInterval.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADSiteLinkInterval.ps1' -Parameters @{ Identity = $linkName; Minutes = 30 }
            $actual = Get-ADReplicationSiteLink -Identity $linkName -Properties ReplicationFrequencyInMinutes -Server $adServer
            Assert-Lab -Condition ($actual.ReplicationFrequencyInMinutes -eq 30) -Message 'The temporary replication interval did not change.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADReplicationSchedule.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADReplicationSchedule.ps1' -Parameters @{ Identity = $linkName; StartHour = 9; EndHour = 17 }
            $actual = Get-ADReplicationSiteLink -Identity $linkName -Properties ReplicationSchedule -Server $adServer
            $slots = $actual.ReplicationSchedule.RawSchedule
            foreach ($day in 0..6) {
                Assert-Lab -Condition (-not $slots[$day, 8, 3] -and $slots[$day, 9, 0] -and $slots[$day, 16, 3] -and -not $slots[$day, 17, 0]) -Message 'The replication window must start at 09:00 and end before 17:00.'
            }
        }

        # Creation and edits use different documentation subnets. No write can target an existing subnet after a failed create.
        Invoke-LabCheck -Command 'ActiveDirectory/ADSubnetCreate.ps1' -Test {
            $result = Invoke-SnippetFile -Path 'ActiveDirectory/ADSubnetCreate.ps1' -Parameters @{ Name = $secondSubnet; Site = $siteA; Description = $marker }
            $actual = Get-ADReplicationSubnet -Identity $secondSubnet -Properties Site, Description -Server $adServer
            Assert-Lab -Condition ($result.Name -eq $secondSubnet -and $actual.Description -eq $marker -and $actual.Site -eq $siteOne.DistinguishedName) -Message 'The new subnet was not assigned to the first test site.'
        }
        $ownedSubnet = New-ADReplicationSubnet -Name $subnetName -Description $marker -Site $siteA -Server $adServer -PassThru
        Invoke-LabCheck -Command 'ActiveDirectory/ADSubnetDescription.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADSubnetDescription.ps1' -Parameters @{ Identity = $subnetName; Description = $updated; Server = $adServer }
            $actual = Get-ADReplicationSubnet -Identity $subnetName -Properties Description -Server $adServer
            Assert-Lab -Condition ($actual.Description -eq $updated) -Message 'The subnet description did not persist.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADSubnetLocation.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADSubnetLocation.ps1' -Parameters @{ Identity = $subnetName; Location = 'Lab/West'; Server = $adServer }
            $actual = Get-ADReplicationSubnet -Identity $subnetName -Properties Location -Server $adServer
            Assert-Lab -Condition ($actual.Location -eq 'Lab/West') -Message 'The subnet location did not persist.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADSubnetSite.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADSubnetSite.ps1' -Parameters @{ Identity = $subnetName; Site = $siteB }
            $actual = Get-ADReplicationSubnet -Identity $subnetName -Properties Site -Server $adServer
            Assert-Lab -Condition ($actual.ObjectGUID -eq $ownedSubnet.ObjectGUID -and $actual.Site -eq $siteTwo.DistinguishedName) -Message 'The original subnet did not move to the second test site.'
        }
        Invoke-LabCheck -Command 'ActiveDirectory/ADSubnetDelete.ps1' -Test {
            $before = Get-ADReplicationSubnet -Identity $subnetName -Properties Description -Server $adServer
            Assert-Lab -Condition ($before.ObjectGUID -eq $ownedSubnet.ObjectGUID -and $before.Description -in $marker, $updated) -Message 'Unexpected subnet deletion target.'
            $null = Invoke-SnippetFile -Path 'ActiveDirectory/ADSubnetDelete.ps1' -Parameters @{ Identity = $subnetName }
            $left = @(Get-ADReplicationSubnet -Filter "Name -eq '$subnetName'" -Server $adServer)
            Assert-Lab -Condition ($left.Count -eq 0) -Message 'The temporary subnet still exists.'
        }
    }
    finally {
        $ownedFilter = "Description -eq '$marker' -or Description -eq '$updated'"
        foreach ($subnet in Get-ADReplicationSubnet -Filter $ownedFilter -Server $adServer) {
            if ($subnet.Name -notin $subnetName, $secondSubnet) { continue }
            try { Remove-ADReplicationSubnet -Identity $subnet.DistinguishedName -Server $adServer -Confirm:$false }
            catch { $cleanupFailures.Add('subnet') }
        }
        foreach ($link in Get-ADReplicationSiteLink -Filter "Description -eq '$marker'" -Server $adServer) {
            if ($link.Name -ne $linkName) { continue }
            try { Remove-ADReplicationSiteLink -Identity $link.DistinguishedName -Server $adServer -Confirm:$false }
            catch { $cleanupFailures.Add('site link') }
        }
        foreach ($site in Get-ADReplicationSite -Filter $ownedFilter -Server $adServer -Properties ProtectedFromAccidentalDeletion) {
            if ($site.Name -notin $siteA, $siteB, $siteC, $siteD, $renamed) { continue }
            try {
                if ($site.ProtectedFromAccidentalDeletion) {
                    Set-ADReplicationSite -Identity $site.DistinguishedName -ProtectedFromAccidentalDeletion $false -Server $adServer -Confirm:$false
                }
                Remove-ADReplicationSite -Identity $site.DistinguishedName -Server $adServer -Confirm:$false
            }
            catch { $cleanupFailures.Add('site') }
        }
    }
    if ($cleanupFailures.Count) { throw "Directory snippet cleanup failed for $($cleanupFailures -join ', ')." }
}
