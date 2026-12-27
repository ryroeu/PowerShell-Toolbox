#Requires -Version 7.4
# Run under the temporary domain identity after the second controller is online.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    $server = 'DC01.toolbox.test'
    $partition = 'DC=toolbox,DC=test'
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or $LabId -cnotmatch '^[a-f0-9]{12}$') {
        throw 'Directory extension checks require DC01 in the toolbox.test lab.'
    }
    $root = Get-ADRootDSE -Server localhost
    $created = (Get-ADObject -Identity $partition -Server localhost -Properties whenCreated).whenCreated
    $peers = @(Get-ADDomainController -Server localhost -Filter *)
    $addresses = @(Resolve-DnsName -Name $server -Type A -DnsOnly | Where-Object Type -EQ A)
    if ($root.dnsHostName -ne $server -or $root.defaultNamingContext -ne $partition -or $root.rootDomainNamingContext -ne $partition -or
        $peers.Count -ne 2 -or $server -notin $peers.HostName -or 'DC02.toolbox.test' -notin $peers.HostName -or
        -not $created -or $created -lt (Get-Date).AddDays(-2) -or $created -gt (Get-Date).AddMinutes(5) -or
        $addresses.Count -ne 1 -or $addresses[0].IPAddress -ne '10.77.0.4' -or '10.77.0.4' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'Refusing directory extension checks outside the fresh disposable lab.'
    }

    $tag = "U$LabId$([guid]::NewGuid().ToString('N').Substring(0, 5))"
    $prefix = "Toolbox-$tag"
    $unit = $group = $null
    $scratch = [IO.Directory]::CreateTempSubdirectory("$prefix-")
    $backup = Join-Path $scratch.FullName 'memberships.csv'
    $policies = [Collections.Generic.List[guid]]::new()
    try {
        $unit = New-ADOrganizationalUnit -Name $prefix -Path $partition -Server $server -ProtectedFromAccidentalDeletion:$false -PassThru
        $path = $unit.DistinguishedName
        $group = New-ADGroup -Name "$($tag)G" -SamAccountName "$($tag)G" -Path $path -GroupScope Global -GroupCategory Security -Server $server -PassThru
        Invoke-LabCheck -Command 'New-DirectoryUser' -Detail 'Disabled account, generated password, department, UPN and one explicit group.' -Test {
            $row = New-DirectoryUser -Name $tag -SamAccountName $tag -Path $path -Department $prefix -UserPrincipalName "$tag@$DomainName" -Group $group.DistinguishedName -Server $server
            try {
                $account = Get-ADUser -Identity $tag -Properties Department, pwdLastSet, memberOf -Server $server
                Assert-Lab -Condition ($account.DistinguishedName -eq "CN=$tag,$path" -and $account.DistinguishedName -eq $row.DistinguishedName -and -not $account.Enabled) -Message 'The account is missing, enabled or misplaced.'
                Assert-Lab -Condition ($account.Department -eq $prefix -and $account.UserPrincipalName -eq "$tag@$DomainName" -and $account.pwdLastSet -eq 0) -Message 'Unexpected onboarding details or password change flag.'
                Assert-Lab -Condition ($account.memberOf.Count -eq 1 -and $group.DistinguishedName -in $account.memberOf -and $row.NewPassword -is [securestring] -and $row.NewPassword.Length -ge 20) -Message 'Unexpected group membership or password result.'
            }
            finally { if ($row.NewPassword -is [securestring]) { $row.NewPassword.Dispose() } }
        }

        # Use a second disabled account so the backup check is independent of onboarding.
        $leaver = New-ADUser -Name "$($tag)X" -SamAccountName "$($tag)X" -Path $path -Enabled:$false -Server $server -PassThru
        Add-ADGroupMember -Identity $group.ObjectGUID -Members $leaver -Server $server
        Invoke-LabCheck -Command 'Remove-DepartedUser' -Detail 'Verified the primary and direct groups in a CSV before deleting an isolated disabled account.' -Test {
            $row = Remove-DepartedUser -Identity $leaver.DistinguishedName -MembershipBackupPath $backup -RemoveAccount -Server $server
            $saved = @(Import-Csv -LiteralPath $backup)
            $direct = @($saved | Where-Object Membership -EQ Direct)
            $primary = @($saved | Where-Object Membership -EQ Primary)
            $remaining = @(Get-ADUser -SearchBase $path -Filter * -Server $server)
            Assert-Lab -Condition ($row.MembershipBackupPath -eq $backup -and $leaver.ObjectGUID -notin $remaining.ObjectGUID -and $saved.Count -eq 2) -Message 'Departure did not save two memberships and delete the test account.'
            Assert-Lab -Condition ($direct.Count -eq 1 -and $direct[0].GroupGuid -eq $group.ObjectGUID -and $direct[0].UserGuid -eq $leaver.ObjectGUID -and $primary.Count -eq 1 -and $primary[0].Group -eq 'Domain Users') -Message 'Incorrect group identities in the backup.'
        }
        Invoke-LabCheck -Command 'Compare-GroupPolicySettings' -Detail 'Two unlinked policies with opposing values for one user setting, plus an identical comparison.' -Test {
            $options = @{ Server = $server; Domain = $DomainName }
            foreach ($value in '0', '1') {
                $policy = New-GPO @options -Name "$prefix-$value"
                $policies.Add($policy.Id)
                $null = Set-GPRegistryValue @options -Guid $policy.Id -Key 'HKCU\Software\Policies\Microsoft\Windows\Control Panel\Desktop' -ValueName ScreenSaveActive -Type String -Value $value
            }
            $changes = @(Compare-GroupPolicySettings @options -ReferenceName "$prefix-0" -DifferenceName "$prefix-1")
            $same = @(Compare-GroupPolicySettings @options -ReferenceName "$prefix-0" -DifferenceName "$prefix-0")
            Assert-Lab -Condition ($changes.Count -gt 0 -and 'User' -in $changes.Scope -and 'Computer' -notin $changes.Scope -and $same.Count -eq 0) -Message 'The policy comparison did not isolate the changed user setting.'
        }
    }
    finally {
        $failures = [Collections.Generic.List[string]]::new()
        foreach ($id in $policies) {
            try { Remove-GPO -Guid $id -Domain $DomainName -Server $server -Confirm:$false }
            catch { $failures.Add('policy') }
        }
        if ($unit) {
            try {
                foreach ($user in Get-ADUser -SearchBase $unit.DistinguishedName -SearchScope OneLevel -Filter * -Server $server) {
                    if ($user.SamAccountName -in $tag, "$($tag)X") { Remove-ADUser -Identity $user.ObjectGUID -Server $server -Confirm:$false }
                }
                if ($group) { Remove-ADGroup -Identity $group.ObjectGUID -Server $server -Confirm:$false }
                Remove-ADOrganizationalUnit -Identity $unit.ObjectGUID -Server $server -Confirm:$false
            }
            catch { $failures.Add('directory') }
        }
        Remove-Item -LiteralPath $scratch.FullName -Recurse -Force
        if ($failures.Count) { throw "Directory extension fixture cleanup failed for $($failures -join ', ')." }
    }
}
