#Requires -Version 7.4
# Dot-sourced by the guest runner after it checks the VM identity, lab tag and creation marker.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $LabId -cnotmatch '^[0-9a-f]{12}$' -or $DomainName -ne 'toolbox.test') {
        throw 'Directory tests require the disposable toolbox.test lab on DC01.'
    }

    $adServer = 'DC01.toolbox.test'
    $domainDn = 'DC=toolbox,DC=test'
    # Check the local directory independently of DNS before making any change.
    $rootDse = Get-ADRootDSE -Server 'localhost'
    $forest = Get-ADForest -Server 'localhost'
    $created = (Get-ADObject -Server 'localhost' -Identity $domainDn -Properties whenCreated).whenCreated
    $controllers = @(Get-ADDomainController -Server 'localhost' -Filter *)
    if ($rootDse.dnsHostName -ne $adServer -or $rootDse.defaultNamingContext -ne $domainDn -or
        $rootDse.rootDomainNamingContext -ne $domainDn -or $forest.Name -ne $DomainName -or
        @($forest.Domains).Count -ne 1 -or $DomainName -notin $forest.Domains -or
        $controllers.Count -ne 2 -or $adServer -notin $controllers.HostName -or 'DC02.toolbox.test' -notin $controllers.HostName -or
        -not $created -or $created -lt (Get-Date).AddDays(-2) -or $created -gt (Get-Date).AddMinutes(5)) {
        throw 'Refusing directory tests outside the fresh, single-domain lab forest.'
    }

    $addresses = @(Resolve-DnsName -Name $adServer -Type A -DnsOnly | Where-Object Type -EQ A | ForEach-Object IPAddress)
    if ($addresses.Count -ne 1 -or $addresses[0] -ne '10.77.0.4' -or '10.77.0.4' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'DC01 must resolve to the local lab address.'
    }

    # Recycle Bin activation cannot be undone before the lab is destroyed.
    $recycleBin = Get-ADOptionalFeature -Server $adServer -Identity 'Recycle Bin Feature'
    if ($recycleBin.EnabledScopes.Count) {
        Skip-LabCheck -Command 'Enable-DirectoryRecycleBin' -Reason 'Already enabled before this suite.'
    }
    else {
        Invoke-LabCheck -Command 'Enable-DirectoryRecycleBin' -Test {
            $null = Enable-DirectoryRecycleBin -Server $adServer
            $feature = Get-ADOptionalFeature -Server $adServer -Identity 'Recycle Bin Feature'
            Assert-Lab -Condition ($feature.EnabledScopes.Count -gt 0) -Message 'The Recycle Bin did not become active.'
        }
    }

    $nonce = [guid]::NewGuid().ToString('N')
    $tag = "T$LabId$($nonce.Substring(0, 4))"
    $marker = "Toolbox-$LabId-$nonce"
    $mail = "$tag@$DomainName"
    $labOu = $null
    $scratch = $null
    $cleanupFailures = [Collections.Generic.List[string]]::new()
    try {
        $labOu = New-ADOrganizationalUnit -Name $marker -Path $domainDn -Description $marker -Server $adServer -ProtectedFromAccidentalDeletion:$false -PassThru
        $base = $labOu.DistinguishedName
        $scratch = [IO.Directory]::CreateTempSubdirectory("Toolbox-$tag-")
        $units = @{}
        foreach ($unitName in 'Move', 'Delete', 'Archive', 'Empty') {
            $units[$unitName] = New-ADOrganizationalUnit -Name $unitName -Path $base -Description $marker -Server $adServer -ProtectedFromAccidentalDeletion:($unitName -eq 'Empty') -PassThru
        }

        # No fixture can sign in. The two bulk operations get separate one-user search bases.
        $adUsers = @{}
        foreach ($key in 'A', 'B', 'M', 'D', 'X') {
            $container = switch ($key) {
                'M' { $units.Move.DistinguishedName }
                'D' { $units.Delete.DistinguishedName }
                default { $base }
            }
            $userName = "$tag$key"
            $adUsers[$key] = New-ADUser -Name $userName -SamAccountName $userName -DisplayName $userName -Enabled:$false -Path $container -Description $marker -Server $adServer -PassThru
        }
        $source = $adUsers.A
        $destination = $adUsers.B
        Set-ADUser -Identity $source.ObjectGUID -EmailAddress $mail -Server $adServer
        Set-ADUser -Identity $destination.ObjectGUID -EmailAddress $mail -PasswordNeverExpires:$true -Server $adServer
        $labGroup = New-ADGroup -Name "${tag}G" -SamAccountName "${tag}G" -GroupScope Global -GroupCategory Security -Path $base -Description $marker -Server $adServer -PassThru
        $outerGroup = New-ADGroup -Name "${tag}N" -SamAccountName "${tag}N" -GroupScope Global -GroupCategory Security -Path $base -Description $marker -Server $adServer -PassThru
        Add-ADGroupMember -Identity $labGroup.ObjectGUID -Members $source -Server $adServer
        Add-ADGroupMember -Identity $outerGroup.ObjectGUID -Members $labGroup -Server $adServer

        Invoke-LabCheck -Command 'Find-DirectoryUser' -Test {
            $rows = @(Find-DirectoryUser -Name $source.SamAccountName -Server $adServer)
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].DistinguishedName -eq $source.DistinguishedName -and $rows[0].mail -eq $mail) -Message 'User search returned unexpected identity or mail.'
        }
        Invoke-LabCheck -Command 'Get-DirectoryUserReport' -Test {
            $rows = @(Get-DirectoryUserReport -SearchBase $base -Status Disabled -Server $adServer)
            $unexpected = @($rows | Where-Object { $_.Enabled -or $_.SamAccountName -notin $adUsers.Values.SamAccountName })
            Assert-Lab -Condition ($rows.Count -eq 5 -and -not $unexpected.Count) -Message 'Disabled report did not match the five test users.'
        }
        Invoke-LabCheck -Command 'Find-DuplicateAddress' -Test {
            # The toolbox queries by domain, which may select DC02 before the new users replicate.
            for ($retry = 0; $retry -lt 12; $retry++) {
                $rows = @(Find-DuplicateAddress -Address $mail -Server $adServer)
                if ($rows.Count -eq 2) { break }
                Start-Sleep -Seconds 5
            }
            Assert-Lab -Condition ($rows.Count -eq 2 -and $source.DistinguishedName -in $rows.DistinguishedName -and $destination.DistinguishedName -in $rows.DistinguishedName) -Message 'Duplicate mail search missed a test user.'
        }
        Invoke-LabCheck -Command 'Unlock-DirectoryUser' -Detail 'One already-unlocked disabled account. No lockout induced.' -Test {
            $row = Unlock-DirectoryUser -Identity $source.DistinguishedName -Server $adServer
            Assert-Lab -Condition ($row.User -eq $source.SamAccountName -and $row.Result -eq 'Was not locked') -Message 'Unexpected lockout state.'
        }
        Skip-LabCheck -Command 'Get-LockoutSource' -Reason 'No synthetic lockout event. No failed sign-ins are generated.'
        Skip-LabCheck -Command 'Test-DirectoryCredential' -Reason 'All fixture users stay disabled. No sign-in attempts are made.'
        Invoke-LabCheck -Command 'Reset-DirectoryPassword' -Test {
            $reset = Reset-DirectoryPassword -Identity $source.DistinguishedName -KeepPassword -Server $adServer
            try {
                $actual = Get-ADUser -Identity $source.ObjectGUID -Properties PasswordLastSet -Server $adServer
                Assert-Lab -Condition ($reset.NewPassword -is [securestring] -and $reset.NewPassword.Length -gt 0 -and -not $reset.Problems -and $actual.PasswordLastSet -and -not $actual.Enabled) -Message 'Password reset or secure result check failed.'
            }
            finally { if ($reset.NewPassword -is [securestring]) { $reset.NewPassword.Dispose() } }
        }
        Invoke-LabCheck -Command 'Reset-PasswordExpiry' -Test {
            $row = Reset-PasswordExpiry -Identity $destination.DistinguishedName -Server $adServer
            $actual = Get-ADUser -Identity $destination.ObjectGUID -Properties PasswordNeverExpires -Server $adServer
            Assert-Lab -Condition ($row.Changed -and $actual.PasswordNeverExpires -eq $false) -Message 'Password expiration flag was not reset.'
        }
        Invoke-LabCheck -Command 'Set-HomeFolder' -Test {
            $homeRoot = "\\DC01\$tag"
            $row = Set-HomeFolder -Identity $source.DistinguishedName -HomeRoot $homeRoot -HomeDrive 'H:' -Server $adServer
            $actual = Get-ADUser -Identity $source.ObjectGUID -Properties HomeDirectory, HomeDrive -Server $adServer
            Assert-Lab -Condition ($actual.HomeDrive -eq 'H:' -and $actual.HomeDirectory -eq "$homeRoot\$($source.SamAccountName)" -and $row.HomeFolder -eq $actual.HomeDirectory) -Message 'Stored home folder does not match the report.'
        }
        Invoke-LabCheck -Command 'Get-GroupMemberReport' -Test {
            $rows = @(Get-GroupMemberReport -Group $outerGroup.DistinguishedName -Server $adServer)
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].DistinguishedName -eq $source.DistinguishedName) -Message 'Nested group did not resolve to the test user.'
        }
        Invoke-LabCheck -Command 'Get-GroupObjectPermission' -Test {
            $rows = @(Get-GroupObjectPermission -Group $labGroup.DistinguishedName -IncludeInherited -Server $adServer)
            $acl = Get-ADGroup -Identity $labGroup.ObjectGUID -Properties nTSecurityDescriptor -Server $adServer
            Assert-Lab -Condition ($rows.Count -gt 0 -and $rows.Count -eq $acl.nTSecurityDescriptor.Access.Count -and $rows[0].Group -eq $labGroup.Name) -Message 'Group ACL report does not match AD.'
        }
        Invoke-LabCheck -Command 'Get-FolderAccessMember' -Test {
            $acl = Get-Acl -LiteralPath $scratch.FullName
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($labGroup.SID, 'Read', 'Allow'))
            Set-Acl -LiteralPath $scratch.FullName -AclObject $acl
            $rows = @(Get-FolderAccessMember -Path $scratch.FullName -Server $adServer | Where-Object User -EQ $source.SamAccountName)
            Assert-Lab -Condition ($rows.Count -ge 1 -and $rows[0].Access -eq 'Allow' -and $rows[0].Enabled -eq $false) -Message 'The fixture folder group did not expand to its disabled member.'
        }
        Invoke-LabCheck -Command 'Copy-GroupMembership' -Test {
            $rows = @(Copy-GroupMembership -SourceUser $source.DistinguishedName -DestinationUser $destination.DistinguishedName -Server $adServer)
            $members = @(Get-ADGroupMember -Identity $labGroup.ObjectGUID -Server $adServer)
            Assert-Lab -Condition ($labGroup.Name -in $rows.Group -and $destination.ObjectGUID -in $members.ObjectGUID) -Message 'New membership was not present in the group.'
        }

        Invoke-LabCheck -Command 'New-OrganizationalUnit' -Test {
            $row = New-OrganizationalUnit -Name 'Created' -Path $base -Description $marker -Server $adServer
            $unit = Get-ADOrganizationalUnit -Identity "OU=Created,$base" -Properties ProtectedFromAccidentalDeletion -Server $adServer
            Assert-Lab -Condition ($row.DistinguishedName -eq $unit.DistinguishedName -and $unit.ProtectedFromAccidentalDeletion) -Message 'New OU is missing or unprotected.'
        }
        Invoke-LabCheck -Command 'Remove-OrganizationalUnit' -Detail 'Empty, protected test OU only.' -Test {
            $row = Remove-OrganizationalUnit -Identity $units.Empty.DistinguishedName -Server $adServer
            $remaining = @(Get-ADOrganizationalUnit -SearchBase $base -Filter "Name -eq 'Empty'" -Server $adServer)
            Assert-Lab -Condition ($row.ObjectsInside -eq 0 -and $row.Deleted -eq $units.Empty.DistinguishedName -and -not $remaining.Count) -Message 'Protected empty OU was not removed.'
        }
        Invoke-LabCheck -Command 'Move-DirectoryObject' -Test {
            $row = Move-DirectoryObject -Name $outerGroup.DistinguishedName -TargetPath $units.Archive.DistinguishedName -Server $adServer
            $actual = Get-ADGroup -Identity $outerGroup.ObjectGUID -Server $adServer
            Assert-Lab -Condition ($actual.DistinguishedName -eq "CN=$($outerGroup.Name),$($units.Archive.DistinguishedName)" -and $row.Now -eq $actual.DistinguishedName) -Message 'The same group did not arrive in the archive OU.'
        }
        Invoke-LabCheck -Command 'Move-StaleDirectoryUser' -Detail 'One disabled synthetic account in a separate OU.' -Test {
            $moveBase = $units.Move.DistinguishedName
            $before = @(Get-ADUser -SearchBase $moveBase -Filter * -Server $adServer)
            Assert-Lab -Condition ($before.Count -eq 1 -and $before[0].ObjectGUID -eq $adUsers.M.ObjectGUID) -Message 'Unexpected move candidates.'
            $row = Move-StaleDirectoryUser -SearchBase $moveBase -Status Disabled -TargetPath $units.Archive.DistinguishedName -Server $adServer
            $actual = Get-ADUser -Identity $adUsers.M.ObjectGUID -Server $adServer
            Assert-Lab -Condition ($row.Result -eq 'Moved' -and $actual.DistinguishedName -eq "CN=$($adUsers.M.Name),$($units.Archive.DistinguishedName)") -Message 'Disabled user did not reach the archive OU.'
        }
        Invoke-LabCheck -Command 'Remove-StaleDirectoryUser' -Detail 'One disabled synthetic account in a separate OU.' -Test {
            $deleteBase = $units.Delete.DistinguishedName
            $before = @(Get-ADUser -SearchBase $deleteBase -Filter * -Server $adServer)
            Assert-Lab -Condition ($before.Count -eq 1 -and $before[0].ObjectGUID -eq $adUsers.D.ObjectGUID) -Message 'Unexpected deletion candidates.'
            $row = Remove-StaleDirectoryUser -SearchBase $deleteBase -Status Disabled -Server $adServer
            $remaining = @(Get-ADUser -SearchBase $deleteBase -Filter * -Server $adServer)
            Assert-Lab -Condition ($row.Result -eq 'Deleted' -and -not $remaining.Count) -Message 'Disabled test account remains.'
        }
        Invoke-LabCheck -Command 'Remove-DepartedUser' -Detail 'Temporary home folder and disabled account only. No Exchange mailbox.' -Test {
            $folder = Join-Path $scratch.FullName $adUsers.X.SamAccountName
            $null = New-Item -ItemType Directory -Path $folder
            Set-Content -LiteralPath (Join-Path $folder 'fixture.txt') -Value $tag
            $row = Remove-DepartedUser -Identity $adUsers.X.DistinguishedName -UserDataRoot $scratch.FullName -RemoveAccount -Server $adServer
            $remaining = @(Get-ADUser -SearchBase $base -Filter * -Server $adServer)
            Assert-Lab -Condition ($row.User -eq $adUsers.X.SamAccountName -and $adUsers.X.ObjectGUID -notin $remaining.ObjectGUID -and -not (Test-Path -LiteralPath $folder)) -Message 'Offboarding left the test account or folder behind.'
        }

        # Delete an independent fixture so restore coverage does not depend on either cleanup tool.
        $trash = New-ADGroup -Name "${tag}R" -SamAccountName "${tag}R" -GroupScope Global -Path $base -Description $marker -Server $adServer -PassThru
        Remove-ADGroup -Identity $trash.ObjectGUID -Server $adServer -Confirm:$false
        Invoke-LabCheck -Command 'Get-DeletedObject' -Test {
            $rows = @(Get-DeletedObject -Name $trash.Name -Days 1 -Server $adServer)
            Assert-Lab -Condition ($trash.ObjectGUID -in $rows.ObjectGUID) -Message 'Recently deleted fixture was missing from the report.'
        }
        if ((Get-ADOptionalFeature -Server $adServer -Identity 'Recycle Bin Feature').EnabledScopes.Count) {
            Invoke-LabCheck -Command 'Restore-DeletedObject' -Test {
                $row = Restore-DeletedObject -ObjectGuid $trash.ObjectGUID -TargetPath $base -Server $adServer
                $actual = Get-ADGroup -Identity $trash.ObjectGUID -Server $adServer
                Assert-Lab -Condition ($actual.DistinguishedName -eq $trash.DistinguishedName -and $row.DistinguishedName -eq $actual.DistinguishedName) -Message 'Original group GUID and location were not restored.'
            }
        }
        else { Skip-LabCheck -Command 'Restore-DeletedObject' -Reason 'Directory Recycle Bin is unavailable.' }
    }
    finally {
        if ($scratch) {
            try { Remove-Item -LiteralPath $scratch.FullName -Recurse -Force }
            catch { $cleanupFailures.Add('temporary folder') }
        }
        if ($labOu) {
            # Never recursively remove an OU. Delete only objects with this run's unique marker, children first.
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

    # No production or default site links are used. These empty sites have no domain controllers.
    $siteA = "$tag-A"
    $siteB = "$tag-B"
    $siteC = "$tag-C"
    $testLink = "$tag-Link"
    $subnetName = '2001:db8:{0:x}:{1:x}::/64' -f (Get-Random -Minimum 1 -Maximum 65536), (Get-Random -Minimum 1 -Maximum 65536)
    try {
        foreach ($siteName in $siteA, $siteB) {
            New-ADReplicationSite -Name $siteName -Description $marker -ProtectedFromAccidentalDeletion:$false -Server $adServer
        }
        New-ADReplicationSiteLink -Name $testLink -SitesIncluded $siteA, $siteB -Description $marker -Cost 150 -Server $adServer
        Invoke-LabCheck -Command 'Get-DirectorySite' -Test {
            $rows = @(Get-DirectorySite -Server $adServer)
            Assert-Lab -Condition ($siteA -in $rows.Site -and $siteB -in $rows.Site) -Message 'Site list omitted a test site.'
        }
        Invoke-LabCheck -Command 'Get-SiteLink' -Test {
            $row = Get-SiteLink -Server $adServer | Where-Object Name -EQ $testLink
            Assert-Lab -Condition ($row.Cost -eq 150 -and $siteA -in ($row.Sites -split ', ') -and $siteB -in ($row.Sites -split ', ')) -Message 'Site link members or cost did not match.'
        }
        Invoke-LabCheck -Command 'New-DirectorySite' -Test {
            $row = New-DirectorySite -Name $siteC -SiteLink $testLink -Description $marker -Server $adServer
            $link = Get-ADReplicationSiteLink -Identity $testLink -Properties SitesIncluded -Server $adServer
            Assert-Lab -Condition ($row.Site -eq $siteC -and $row.DistinguishedName -in $link.SitesIncluded) -Message 'New site was not attached to the test link.'
        }
        Invoke-LabCheck -Command 'Set-DirectorySite' -Test {
            $row = Set-DirectorySite -Name $siteA -Location 'Lab/West' -Server $adServer
            $actual = Get-ADReplicationSite -Identity $siteA -Properties Location -Server $adServer
            Assert-Lab -Condition ($row.Location -eq 'Lab/West' -and $actual.Location -eq 'Lab/West') -Message 'Site location did not persist.'
        }
        Invoke-LabCheck -Command 'Set-SiteLink' -Test {
            $row = Set-SiteLink -Name $testLink -Cost 125 -IntervalMinutes 30 -StartHour 9 -EndHour 17 -Server $adServer
            $link = Get-ADReplicationSiteLink -Identity $testLink -Properties ReplicationSchedule -Server $adServer
            $slots = $link.ReplicationSchedule.RawSchedule
            Assert-Lab -Condition ($row.Cost -eq 125 -and $row.IntervalMinutes -eq 30 -and $slots[0, 9, 0] -and $slots[0, 16, 3] -and -not $slots[0, 17, 0]) -Message 'Site link cost, interval or exclusive end time is incorrect.'
        }
        Invoke-LabCheck -Command 'New-DirectorySubnet' -Test {
            $row = New-DirectorySubnet -Subnet $subnetName -Site $siteA -Description $marker -Server $adServer
            $actual = Get-ADReplicationSubnet -Identity $subnetName -Properties Site -Server $adServer
            Assert-Lab -Condition ($row.Name -eq $subnetName -and $actual.Site -eq (Get-ADReplicationSite -Identity $siteA -Server $adServer).DistinguishedName) -Message 'New subnet was not assigned to its site.'
        }
        $ownedSubnet = Get-ADReplicationSubnet -Filter "Description -eq '$marker'" -Server $adServer | Where-Object Name -EQ $subnetName
        if ($ownedSubnet) {
            Invoke-LabCheck -Command 'Set-DirectorySubnet' -Test {
                $row = Set-DirectorySubnet -Subnet $subnetName -Site $siteB -Location 'Lab/East' -Server $adServer
                $actual = Get-ADReplicationSubnet -Identity $subnetName -Properties Site, Location -Server $adServer
                Assert-Lab -Condition ($row.Name -eq $subnetName -and $actual.Location -eq 'Lab/East' -and $actual.Site -eq (Get-ADReplicationSite -Identity $siteB -Server $adServer).DistinguishedName) -Message 'Subnet move did not persist.'
            }
            Invoke-LabCheck -Command 'Remove-DirectorySubnet' -Test {
                $null = Remove-DirectorySubnet -Subnet $subnetName -Server $adServer
                $left = @(Get-ADReplicationSubnet -Filter "Name -eq '$subnetName'" -Server $adServer)
                Assert-Lab -Condition (-not $left.Count) -Message 'Test subnet still exists.'
            }
        }
        else {
            Skip-LabCheck -Command 'Set-DirectorySubnet' -Reason 'No owned subnet was created.'
            Skip-LabCheck -Command 'Remove-DirectorySubnet' -Reason 'No owned subnet was created.'
        }
    }
    finally {
        try {
            foreach ($subnet in Get-ADReplicationSubnet -Filter "Description -eq '$marker'" -Server $adServer) {
                if ($subnet.Name -eq $subnetName) { Remove-ADReplicationSubnet -Identity $subnet.DistinguishedName -Server $adServer -Confirm:$false }
            }
        }
        catch { $cleanupFailures.Add('subnet') }
        try {
            foreach ($link in Get-ADReplicationSiteLink -Filter "Description -eq '$marker'" -Server $adServer) {
                if ($link.Name -eq $testLink) { Remove-ADReplicationSiteLink -Identity $link.DistinguishedName -Server $adServer -Confirm:$false }
            }
        }
        catch { $cleanupFailures.Add('site link') }
        foreach ($site in Get-ADReplicationSite -Filter "Description -eq '$marker'" -Server $adServer -Properties ProtectedFromAccidentalDeletion) {
            if ($site.Name -notin $siteA, $siteB, $siteC) { continue }
            try {
                if ($site.ProtectedFromAccidentalDeletion) {
                    Set-ADReplicationSite -Identity $site.DistinguishedName -ProtectedFromAccidentalDeletion $false -Server $adServer -Confirm:$false
                }
                Remove-ADReplicationSite -Identity $site.DistinguishedName -Server $adServer -Confirm:$false
            }
            catch { $cleanupFailures.Add('site') }
        }
    }
    if ($cleanupFailures.Count) { throw "Directory fixture cleanup failed for $($cleanupFailures -join ', ')." }
}
