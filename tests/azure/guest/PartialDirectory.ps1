#Requires -Version 7.4
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    $server = 'DC01.toolbox.test'
    $target = 'SRV01.toolbox.test'
    $partition = 'DC=toolbox,DC=test'
    $root = Get-ADRootDSE -Server localhost
    $forest = Get-ADForest -Server localhost
    $created = (Get-ADObject -Server localhost -Identity $partition -Properties whenCreated).whenCreated
    if ($DomainName -ne 'toolbox.test' -or $root.defaultNamingContext -ne $partition -or
        $root.rootDomainNamingContext -ne $partition -or $root.dnsHostName -ne $server -or
        $forest.SchemaMaster -ne $server -or @($forest.Domains).Count -ne 1 -or
        @(Get-ADDomainController -Server localhost -Filter *).Count -ne 1 -or @(Get-ADTrust -Server localhost -Filter *).Count -or
        -not $created -or $created -lt (Get-Date).AddDays(-1) -or $created -gt (Get-Date).AddMinutes(5) -or
        '10.77.0.4' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'Expected the fresh isolated single-controller toolbox.test forest on DC01.'
    }

    Invoke-LabCheck -Command 'Unlock-DirectoryUser' -Detail 'Unlocked one purpose-created user with its own lockout policy and verified LockedOut cleared on DC01.' -Test {
        $name = "U$LabId"
        $user = $policy = $null
        $secret = [securestring]::new()
        try {
            foreach ($c in ([Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)) + 'aK1!').ToCharArray()) {
                $secret.AppendChar($c)
            }
            $user = New-ADUser -Name $name -SamAccountName $name -Enabled $true -AccountPassword $secret -Server $server -PassThru -AccountExpirationDate (Get-Date).AddMinutes(10)
            # Only this newly created user gets the disposable fine-grained policy.
            $policy = New-ADFineGrainedPasswordPolicy -Name "Test-$LabId" -Precedence 1 -Server $server -PassThru -LockoutThreshold 1 -LockoutDuration '00:05:00' -LockoutObservationWindow '00:05:00'
            Add-ADFineGrainedPasswordPolicySubject -Identity $policy -Subjects $user -Server $server
            $effective = Get-ADUserResultantPasswordPolicy -Identity $user -Server $server
            Assert-Lab ($effective.ObjectGUID -eq $policy.ObjectGUID -and $effective.LockoutThreshold -eq 1 -and
                $user.SamAccountName -eq $name) 'The fixture-specific lockout policy was not effective.'

            # One intentional negative login on the new fixture, with no retries or password guesses.
            Add-Type -AssemblyName System.DirectoryServices.AccountManagement
            $context = [DirectoryServices.AccountManagement.PrincipalContext]::new('Domain', $server)
            try {
                $options = [DirectoryServices.AccountManagement.ContextOptions]'Negotiate,Signing,Sealing'
                Assert-Lab (-not $context.ValidateCredentials($name, 'intentionally-invalid', $options)) 'Unexpected authentication on the fixture.'
            }
            finally { $context.Dispose() }
            $locked = Get-ADUser -Identity $user.ObjectGUID -Properties LockedOut -Server $server
            Assert-Lab ($locked.LockedOut -and $locked.SamAccountName -eq $name) 'The disposable user did not enter the locked state.'
            $row = Unlock-DirectoryUser -Identity $locked.DistinguishedName -Server $server
            $after = Get-ADUser -Identity $user.ObjectGUID -Properties LockedOut -Server $server
            Assert-Lab ($row.User -eq $name -and $row.Result -eq 'Unlocked' -and $after.Enabled -and $after.LockedOut -eq $false) 'The user did not return to the unlocked state.'
        }
        finally {
            $secret.Dispose()
            try { if ($user) { Remove-ADUser -Identity $user.ObjectGUID -Server $server -Confirm:$false } }
            finally { if ($policy) { Remove-ADFineGrainedPasswordPolicy -Identity $policy.ObjectGUID -Server $server -Confirm:$false } }
        }
    }

    Invoke-LabCheck -Command 'Get-CertificateTemplateRisk' -Detail 'Detected an unresolved synthetic editor SID on an unpublished, non-issuing test template with -All. The default report omitted it.' -Test {
        $pki = "CN=Public Key Services,CN=Services,$($root.configurationNamingContext)"
        $templates = "CN=Certificate Templates,$pki"
        $name = "Tbx$LabId"
        # Never publish a template, grant rights to real users or issue a certificate.
        Assert-Lab (@(Get-ADObject -Server $server -SearchBase $pki -LDAPFilter '(objectClass=pKIEnrollmentService)').Count -eq 0) 'Expected no issuing CAs.'
        $sid = [Security.Principal.SecurityIdentifier]::new('S-1-5-21-0-0-0-513')
        try { $null = $sid.Translate([Security.Principal.NTAccount]); throw 'The test SID must be unresolvable.' }
        catch [Security.Principal.IdentityNotMappedException] { Write-Verbose 'Verified the non-existent domain SID.' }
        $containers = [Collections.Generic.Stack[guid]]::new()
        $template = $null
        try {
            foreach ($container in 'Enrollment Services', 'Certificate Templates') {
                if (-not (Get-ADObject -Server $server -SearchBase $pki -SearchScope OneLevel -LDAPFilter "(cn=$container)")) {
                    $obj = New-ADObject -Server $server -Type container -Name $container -Path $pki -PassThru
                    $containers.Push($obj.ObjectGUID)
                }
            }
            $attributes = @{ displayName = $name; 'msPKI-Enrollment-Flag' = 2; 'msPKI-Template-Schema-Version' = 2; pKIExtendedKeyUsage = '1.3.6.1.5.5.7.3.1' }
            $template = New-ADObject -Server $server -Name $name -Path $templates -Type pKICertificateTemplate -OtherAttributes $attributes -PassThru
            $entry = [DirectoryServices.DirectoryEntry]::new("LDAP://$server/$($template.DistinguishedName)")
            try {
                # PowerShell's ADSI adapter treats ordinary properties as directory attributes.
                $entry.psbase.Options.SecurityMasks = [DirectoryServices.SecurityMasks]::Dacl
                $acl = $entry.psbase.ObjectSecurity
                $acl.AddAccessRule([DirectoryServices.ActiveDirectoryAccessRule]::new($sid, 'WriteProperty', 'Allow'))
                $entry.psbase.ObjectSecurity = $acl
                $entry.psbase.CommitChanges()
            }
            finally { $entry.psbase.Dispose() }
            $rows = @(Get-CertificateTemplateRisk -Server $server -All | Where-Object Template -EQ $name)
            Assert-Lab ($rows.Count -eq 1 -and 'ESC4' -in $rows[0].Risk -and $sid.Value -in $rows[0].OpenEditing -and
                -not $rows[0].PublishedBy -and $rows[0].ManagerApproval -and -not $rows[0].AllowsSignIn) 'The test finding or template properties were incorrect.'
            Assert-Lab (@(Get-CertificateTemplateRisk -Server $server | Where-Object Template -EQ $name).Count -eq 0) 'The unpublished template was returned by default.'
        }
        finally {
            if ($template) { Remove-ADObject -Identity $template.ObjectGUID -Server $server -Confirm:$false }
            foreach ($id in $containers) { Remove-ADObject -Identity $id -Server $server -Confirm:$false }
        }
    }

    # Validate the remote VM marker and Azure instance metadata inside each remote operation.
    $remote = @{ ComputerName = $target; Credential = $LabCredential; ArgumentList = @($LabId, $SubscriptionId) }
    $sessionCheck = {
        param($id, $subscription)
        $ErrorActionPreference = 'Stop'
        . 'C:\Program Files\ToolboxLab\Identity.ps1'
        $expectedComputer = 'SRV01'
        Assert-LabGuest -ComputerName $expectedComputer -Id $id -Subscription $subscription
        $machine = Get-CimInstance Win32_ComputerSystem
        if ($machine.Domain -ne 'toolbox.test' -or $machine.DomainRole -ne 3 -or
            '10.77.0.6' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) { throw 'Expected lab member SRV01.' }
        (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime()
    }

    Invoke-LabCheck -Command 'Restart-RemoteComputer' -Detail 'Restarted SRV01 over WinRM, waited for Back and independently verified a later boot time.' -Test {
        $addresses = @(Resolve-DnsName -Name $target -DnsOnly -Type A | Where-Object Type -EQ A)
        Assert-Lab ($addresses.Count -eq 1 -and $addresses[0].IPAddress -eq '10.77.0.6') 'Refusing a restart outside the member address.'
        $before = Invoke-Command @remote -ScriptBlock $sessionCheck
        Assert-Lab ($before -is [datetime]) 'Missing original boot time.'
        $row = Restart-RemoteComputer -ComputerName $target -Credential $LabCredential -DelaySeconds 5 -Wait -TimeoutMinutes 8
        Assert-Lab ($row.ComputerName -eq $target -and $row.Status -eq 'Back' -and -not $row.Error) "Unexpected restart status $($row.Status). $($row.Error)"
        $after = Invoke-Command @remote -ScriptBlock $sessionCheck
        Assert-Lab ($after -gt $before -and $row.LastRestart.ToUniversalTime() -eq $after) 'The returned restart disagreed with the observed boot time.'
    }

    Invoke-LabCheck -Command 'Get-LapsCoverage' -Detail 'Confirmed an actual Windows LAPS backup on SRV01 and matched its managed expiry to directory metadata without retrieving passwords.' -Test {
        $member = Get-ADComputer -Server $server -Identity SRV01
        Assert-Lab ($member.DNSHostName -eq $target -and $member.DistinguishedName -eq "CN=SRV01,CN=Computers,$partition") 'Expected the fresh SRV01 computer.'
        $null = Invoke-Command @remote -ScriptBlock $sessionCheck
        $schema = @{ Server = $server; SearchBase = $root.schemaNamingContext; LDAPFilter = '(lDAPDisplayName=msLAPS-PasswordExpirationTime)' }
        if (-not (Get-ADObject @schema)) { $null = Update-LapsADSchema -Confirm:$false }
        Assert-Lab (@(Get-ADObject @schema).Count -eq 1) 'The lab schema lacks Windows LAPS expiry metadata.'
        $unit = New-ADOrganizationalUnit -Name "Laps-$LabId" -Path $partition -ProtectedFromAccidentalDeletion:$false -PassThru -Server $server
        $moved = $false
        try {
            $null = Set-LapsADComputerSelfPermission -Identity $unit.DistinguishedName -DomainController $server
            Move-ADObject -Identity $member.ObjectGUID -TargetPath $unit.DistinguishedName -Server $server
            $moved = $true
            $scope = @{ Server = $server; SearchBase = $unit.DistinguishedName }
            $before = @(Get-LapsCoverage @scope)
            Assert-Lab ($before.Count -eq 1 -and $before[0].ComputerName -eq 'SRV01' -and
                ($before[0].Status -eq 'NotManaged' -or ($before[0].Status -eq 'Managed' -and $before[0].Source -eq 'Windows LAPS'))) 'Unexpected initial LAPS state.'
            $lapsCheck = $remote.Clone()
            $lapsCheck.ArgumentList += ($before[0].Status -eq 'Managed')
            Invoke-Command @lapsCheck -ScriptBlock {
                param($id, $subscription, $alreadyManaged)
                $ErrorActionPreference = 'Stop'
                . 'C:\Program Files\ToolboxLab\Identity.ps1'
                $expectedComputer = 'SRV01'
                Assert-LabGuest -ComputerName $expectedComputer -Id $id -Subscription $subscription
                $config = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\LAPS\Config'
                foreach ($path in $config, 'HKLM:\SOFTWARE\Microsoft\Policies\LAPS', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\LAPS') {
                    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).ValueCount) { throw 'Refusing to overwrite an existing LAPS policy.' }
                }
                if ([Environment]::OSVersion.Version.Build -lt 26100) { throw 'Automatic account management requires Server 2025.' }
                # Only a new disabled account is managed. Never rotate the VM provisioning account.
                $localName = "L$id"
                $log = 'Microsoft-Windows-LAPS/Operational'
                $account = Get-LocalUser | Where-Object Name -EQ $localName
                if ($alreadyManaged) {
                    # A retry may find a completed backup after the first event query timed out.
                    $saved = Get-WinEvent -FilterHashtable @{ LogName = $log; Id = 10018 } -MaxEvents 1 -ErrorAction SilentlyContinue
                    if (-not $account -or $account.Enabled -or -not $saved) { throw 'Missing prior lab account or LAPS backup event.' }
                    return
                }
                if ($account) { throw 'Unexpected local account collision.' }
                # Bookmark the log before any policy write. A policy change can trigger its own processing cycle.
                $bookmark = [long](Get-WinEvent -LogName $log -MaxEvents 1 -ErrorAction SilentlyContinue).RecordId
                $createdKey = -not (Test-Path -LiteralPath $config)
                if ($createdKey) { $null = New-Item -Path $config -Force }
                $settings = [ordered]@{
                    AutomaticAccountManagementNameOrPrefix = $localName
                    AutomaticAccountManagementRandomizeName = 0
                    AutomaticAccountManagementTarget = 1
                    AutomaticAccountManagementEnableAccount = 0
                    AutomaticAccountManagementEnabled = 1
                    ADPasswordEncryptionEnabled = 1
                    BackupDirectory = 2
                }
                try {
                    foreach ($key in $settings.Keys) {
                        $kind = if ($settings[$key] -is [string]) { 'String' } else { 'DWord' }
                        $null = New-ItemProperty -LiteralPath $config -Name $key -Value $settings[$key] -PropertyType $kind
                    }
                    $null = Invoke-LapsPolicyProcessing
                    $deadline = (Get-Date).AddSeconds(90)
                    do {
                        $events = @(Get-WinEvent -LogName $log -MaxEvents 64 -ErrorAction SilentlyContinue | Where-Object RecordId -GT $bookmark)
                        $account = Get-LocalUser | Where-Object Name -EQ $localName
                        if (10018 -in $events.Id -and $account -and -not $account.Enabled) { break }
                        Start-Sleep -Seconds 2
                    } until ((Get-Date) -ge $deadline)
                    if (10018 -notin $events.Id -or -not $account -or $account.Enabled) {
                        throw "LAPS backup incomplete. Account present $([bool]$account), enabled $($account.Enabled), event IDs $(($events.Id | Sort-Object -Unique) -join ',')."
                    }
                }
                finally {
                    foreach ($key in @('BackupDirectory') + @($settings.Keys | Where-Object { $_ -ne 'BackupDirectory' })) {
                        if ($key -in (Get-Item -LiteralPath $config).Property) { Remove-ItemProperty -LiteralPath $config -Name $key }
                    }
                    if ($createdKey) { Remove-Item -LiteralPath $config }
                }
            }
            $deadline = (Get-Date).AddSeconds(30)
            do {
                $metadata = Get-ADComputer -Server $server -Identity $member.ObjectGUID -Properties 'msLAPS-PasswordExpirationTime'
                if ($metadata.'msLAPS-PasswordExpirationTime' -gt [datetime]::UtcNow.ToFileTimeUtc()) { break }
                Start-Sleep -Seconds 2
            } until ((Get-Date) -ge $deadline)
            $rows = @(Get-LapsCoverage @scope)
            Assert-Lab ($rows.Count -eq 1 -and $rows[0].ComputerName -eq 'SRV01' -and $rows[0].Status -eq 'Managed' -and
                $rows[0].Source -eq 'Windows LAPS' -and $rows[0].PasswordExpires -gt (Get-Date) -and
                $rows[0].PasswordExpires -eq [datetime]::FromFileTime($metadata.'msLAPS-PasswordExpirationTime')) 'The LAPS expiry did not match the live directory.'
        }
        finally {
            if ($moved) { Move-ADObject -Identity $member.ObjectGUID -TargetPath "CN=Computers,$partition" -Server $server }
            Remove-ADOrganizationalUnit -Identity $unit.ObjectGUID -Server $server -Confirm:$false
        }
    }
}
