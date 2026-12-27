#Requires -Version 7.4
# Dot-sourced by the guest runner on the joined member, before any DHCP role tests.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or $LabId -cnotmatch '^[a-f0-9]{12}$') {
        throw 'Member checks require SRV01 in the toolbox.test lab.'
    }
    $memberPeers = @("DC01.$DomainName", "DC02.$DomainName")
    $memberSystem = Get-CimInstance -ClassName Win32_ComputerSystem
    if ($memberSystem.Domain -ne $DomainName -or $memberSystem.DomainRole -ne 3 -or
        '10.77.0.6' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'Refusing remote checks from an unexpected server.'
    }
    foreach ($server in $memberPeers) {
        $expectedAddress = if ($server -eq $memberPeers[0]) { '10.77.0.4' } else { '10.77.0.5' }
        $addresses = @(Resolve-DnsName -Name $server -Type A -DnsOnly | Where-Object Type -EQ A | ForEach-Object IPAddress)
        if ($addresses.Count -ne 1 -or $addresses[0] -ne $expectedAddress) { throw "$server did not resolve to the lab address." }
    }

    Invoke-LabCheck -Command 'Get-ServerSetupChecklist' -Detail 'Checked SRV01 name, domain, DNS, address, time zone, WinRM and GPMC.' -Test {
        $rows = @(Get-ServerSetupChecklist -ExpectedName SRV01 -ExpectedDomain $DomainName -Feature GPMC -ExpectedTimeZone (Get-TimeZone).Id)
        foreach ($check in 'Computer name', 'Time zone', 'Domain', 'GPMC', 'WinRM listener') {
            Assert-Lab (@($rows | Where-Object { $_.Check -eq $check -and $_.Status -eq 'OK' }).Count -eq 1) "Failed setup check $check."
        }
        Assert-Lab (($rows | Where-Object Check -EQ 'IPv4').Current -like '*10.77.0.6/*') 'Member address missing.'
        Assert-Lab (($rows | Where-Object Check -EQ 'DNS servers').Current -like '*10.77.0.4*') 'Member DNS server missing.'
    }

    Invoke-LabCheck -Command 'Get-ServerTriage' -Detail 'Checked the system drive and five event logs remotely on both controllers.' -Test {
        $rows = @(Get-ServerTriage -ComputerName $memberPeers -Credential $LabCredential -ServerRole DomainController -Hours 1)
        foreach ($server in $memberPeers) {
            $items = @($rows | Where-Object ComputerName -EQ $server)
            foreach ($check in 'System', 'Application', 'Directory Service', 'DNS Server', 'DFS Replication', 'C:') {
                Assert-Lab ($check -in $items.Check) "Missing triage results on $server for $check."
            }
            Assert-Lab ('Unknown' -notin $items.Status) "Incomplete triage for $server."
        }
    }

    Invoke-LabCheck -Command 'Test-DomainTrust' -Test {
        foreach ($server in $memberPeers) {
            $trust = Test-DomainTrust -DomainController $server
            Assert-Lab -Condition ($trust.ComputerName -eq 'SRV01' -and $trust.TrustWorks -eq $true -and -not $trust.Advice) -Message "SRV01 could not verify its secure channel with $server."
        }
    }

    Invoke-LabCheck -Command 'Export-GroupPolicyReport' -Test {
        $path = Join-Path ([IO.Path]::GetTempPath()) "Toolbox-$LabId-$([guid]::NewGuid()).html"
        try {
            $report = Export-GroupPolicyReport -Name 'Default Domain Policy' -Domain $DomainName -Server $memberPeers[0] -DestinationPath $path
            Assert-Lab -Condition ($report.File -eq $path -and $report.SizeKB -gt 0) -Message 'The named policy report was not created on SRV01.'
            $html = Get-Content -LiteralPath $path -Raw -ErrorAction Stop
            Assert-Lab -Condition ($html -match '<html\b' -and $html -match 'Default Domain Policy' -and $html -notmatch 'Default Domain Controllers Policy') -Message 'The named report did not isolate the requested policy.'
        }
        finally { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction Stop } }
    }

    Invoke-LabCheck -Command 'Get-WindowsComponent' -Test {
        $features = @(Get-WindowsComponent -Name '*' -InstalledOnly)
        foreach ($feature in 'GPMC', 'RSAT-AD-PowerShell', 'RSAT-DNS-Server') {
            $match = @($features | Where-Object Name -EQ $feature)
            Assert-Lab -Condition ($match.Count -eq 1 -and $match[0].State -eq 'Installed' -and $match[0].DisplayName) -Message "ServerManager did not return installed feature $feature."
        }
        Assert-Lab -Condition (@($features | Where-Object State -NE 'Installed').Count -eq 0) -Message 'The installed-only list included uninstalled features.'
    }

    # Repeat the existing GPMC installation. Do not install or remove any server roles.
    Invoke-LabCheck -Command 'Add-WindowsComponent' -Detail 'Idempotent Windows Server feature installation' -Test {
        $before = Get-WindowsFeature -Name GPMC -ErrorAction Stop
        Assert-Lab -Condition ($before.Installed -eq $true) -Message 'GPMC was not provisioned. Refusing to change the feature set.'
        $result = Add-WindowsComponent -Name 'GPMC'
        $after = Get-WindowsFeature -Name GPMC -ErrorAction Stop
        Assert-Lab -Condition ($result.Success -eq $true -and $result.Feature -eq 'GPMC' -and $after.Installed) -Message 'Adding the already installed GPMC feature failed.'
    }

    Invoke-LabCheck -Command 'Add-ServerManagementTool' -Detail 'Idempotent Group Policy management tool installation' -Test {
        $before = Get-WindowsFeature -Name GPMC -ErrorAction Stop
        Assert-Lab -Condition ($before.Installed -eq $true) -Message 'The Group Policy management tool was not provisioned.'
        $tool = Add-ServerManagementTool -Tool 'GroupPolicy'
        $after = Get-WindowsFeature -Name GPMC -ErrorAction Stop
        Assert-Lab -Condition ($tool.Tool -eq 'GroupPolicy' -and $tool.State -eq 'Installed' -and $after.Installed) -Message 'The Group Policy management tool result disagrees with ServerManager.'
    }

    Invoke-LabCheck -Command 'Remove-WindowsComponent' -Detail 'Requested removal of an absent Telnet client and verified the payload state stayed the same.' -Test {
        $before = Get-WindowsFeature -Name Telnet-Client -ErrorAction Stop
        Assert-Lab -Condition ($before.Name -eq 'Telnet-Client' -and -not $before.Installed) -Message 'Refusing to remove an installed feature.'
        $result = Remove-WindowsComponent -Name Telnet-Client
        $after = Get-WindowsFeature -Name Telnet-Client -ErrorAction Stop
        Assert-Lab -Condition ($result.Success -and $after.InstallState -eq $before.InstallState) -Message 'Removing the absent feature failed or changed its payload.'
    }

    Invoke-LabCheck -Command 'Get-ComputerInventory' -Test {
        $computer = Get-ComputerInventory -TopProcessCount 3
        Assert-Lab -Condition ($computer.ComputerName -eq 'SRV01' -and $computer.OperatingSystem -like '*Server*2025*') -Message 'Inventory returned the wrong computer or OS.'
        Assert-Lab -Condition ($computer.MemoryGB -gt 0 -and $computer.Processors.Count -gt 0 -and $computer.Disks.Count -gt 0) -Message 'Inventory omitted CPU, memory or disks.'
        Assert-Lab -Condition ($computer.IPAddresses.IPAddress -contains '10.77.0.6' -and $computer.TopProcesses.Count -eq 3) -Message 'Inventory missed the member IP or process limit.'
    }

    Invoke-LabCheck -Command 'Get-IPAddressList' -Test {
        $addresses = @(Get-IPAddressList -AddressFamily IPv4)
        Assert-Lab -Condition ($addresses.IPAddress -contains '10.77.0.6' -and $addresses.IPAddress -notcontains '127.0.0.1' -and $addresses.Family -notcontains 'IPv6') -Message 'Unexpected active IPv4 inventory on SRV01.'
    }

    Invoke-LabCheck -Command 'Get-DnsServerSetting' -Test {
        $dns = @(Get-DnsServerSetting)
        Assert-Lab -Condition ($dns.DnsServer -contains '10.77.0.4' -or $dns.DnsServer -contains '10.77.0.5') -Message 'SRV01 does not list a lab DNS server.'
    }

    Invoke-LabCheck -Command 'Test-WmiRepository' -Test {
        $result = Test-WmiRepository
        Assert-Lab -Condition ($result.Healthy -eq $true) -Message 'WMI repository verification failed on SRV01.'
    }

    Invoke-LabCheck -Command 'Test-RemoteSignIn' -Test {
        $sessions = @(Test-RemoteSignIn -ComputerName $memberPeers -Credential $LabCredential)
        foreach ($server in $memberPeers) {
            $session = @($sessions | Where-Object ComputerName -EQ $server)
            Assert-Lab -Condition ($session.Count -eq 1 -and $session[0].SignedIn -eq $true -and -not $session[0].Error) -Message "The provided lab identity could not open a session on $server."
            Assert-Lab -Condition ($session[0].RemoteName -eq $server.Split('.')[0] -and [version]$session[0].PowerShell -ge [version]'5.1') -Message "Unexpected WinRM endpoint for $server."
        }
    }

    Invoke-LabCheck -Command 'Get-WinRmListener' -Test {
        $listeners = @(Get-WinRmListener -ComputerName $memberPeers -Credential $LabCredential)
        foreach ($server in $memberPeers) {
            $enabled = @($listeners | Where-Object { $_.ComputerName -eq $server -and $_.Protocol -eq 'HTTP' -and $_.Port -eq 5985 -and "$($_.Enabled)" -eq 'True' })
            Assert-Lab -Condition ($enabled.Count -gt 0) -Message "Missing the enabled lab WinRM listener on $server."
        }
    }

    Invoke-LabCheck -Command 'Get-ServiceStatus' -Test {
        $services = @(Get-ServiceStatus -Name 'NTDS', 'WinRM' -RunningOnly -ComputerName $memberPeers -Credential $LabCredential)
        foreach ($server in $memberPeers) {
            $running = @($services | Where-Object { $_.ComputerName -eq $server -and $_.Status -eq 'Running' })
            Assert-Lab -Condition ($running.Count -eq 2 -and $running.Name -contains 'NTDS' -and $running.Name -contains 'WinRM') -Message "Missing directory or remoting service on $server."
        }
    }

    Invoke-LabCheck -Command 'Get-RegistryValue' -Test {
        foreach ($server in $memberPeers) {
            $value = Get-RegistryValue -ComputerName $server -Credential $LabCredential -Path 'HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -Name 'ComputerName' -ExpectedValue $server.Split('.')[0]
            Assert-Lab -Condition ($value.ComputerName -eq $server -and $value.Matches -eq $true -and $value.Type -eq 'String') -Message "Unexpected computer name in the registry of $server."
        }
    }

    Invoke-LabCheck -Command 'Get-UptimeReport' -Test {
        $rows = @(Get-UptimeReport -ComputerName (@('.') + $memberPeers) -Credential $LabCredential -ThresholdDays 30)
        foreach ($server in @('SRV01') + $memberPeers) {
            $row = @($rows | Where-Object ComputerName -EQ $server)
            Assert-Lab -Condition ($row.Count -eq 1 -and $row[0].LastRestart -gt [datetime]::MinValue -and $row[0].UptimeDays -ge 0 -and $row[0].RestartAdvised -eq $false) -Message "Unexpected uptime for fresh lab host $server."
        }
    }

    Invoke-LabCheck -Command 'Get-BiosInfo' -Test {
        $bios = @(Get-BiosInfo -ComputerName $memberPeers -Credential $LabCredential)
        foreach ($server in $memberPeers) {
            $row = @($bios | Where-Object ComputerName -EQ $server)
            Assert-Lab -Condition ($row.Count -eq 1 -and $row[0].Manufacturer -and $row[0].Version) -Message "Remote CIM did not return BIOS information for $server."
        }
    }

    Invoke-LabCheck -Command 'Get-DiskSpaceReport' -Test {
        $rows = @(Get-DiskSpaceReport -ComputerName $memberPeers -Credential $LabCredential -WarningPercent 10)
        foreach ($server in $memberPeers) {
            $drive = @($rows | Where-Object { $_.ComputerName -eq $server -and $_.Drive -eq 'C:' })
            Assert-Lab -Condition ($drive.Count -eq 1 -and $drive[0].SizeGB -gt 0 -and $drive[0].FreeGB -ge 0 -and $drive[0].FreeGB -le $drive[0].SizeGB) -Message "Missing or invalid OS disk for $server."
            Assert-Lab -Condition ($drive[0].FreePercent -ge 0 -and $drive[0].FreePercent -le 100 -and $drive[0].Low -is [bool]) -Message "Invalid disk threshold result for $server."
        }
    }

    Invoke-LabCheck -Command 'Get-PendingReboot' -Test {
        $rows = @(Get-PendingReboot -ComputerName $memberPeers -Credential $LabCredential -IncludeFileRename)
        foreach ($server in $memberPeers) {
            $row = @($rows | Where-Object ComputerName -EQ $server)
            Assert-Lab -Condition ($row.Count -eq 1 -and $row[0].LastBootTime -and -not $row[0].Error) -Message "Incomplete pending reboot data from $server."
            Assert-Lab -Condition ($row[0].RebootPending -eq (@($row[0].Reason).Count -gt 0)) -Message "Inconsistent reboot flag and reasons on $server."
        }
    }

    Invoke-LabCheck -Command 'Copy-FileToComputer' -Test {
        # Verify a single, uniquely named text file over WinRM after the toolbox copies it over SMB.
        $leaf = "Toolbox-$LabId-$([guid]::NewGuid()).txt"
        $source = Join-Path ([IO.Path]::GetTempPath()) $leaf
        $destination = "C:\Windows\Temp\$leaf"
        try {
            Set-Content -LiteralPath $source -Value "File copy check for lab $LabId" -NoNewline -ErrorAction Stop
            $copy = Copy-FileToComputer -SourcePath $source -ComputerName $memberPeers[0] -DestinationFolder 'C:\Windows\Temp' -Credential $LabCredential
            Assert-Lab -Condition ($copy.Copied -eq $true -and $copy.Path -eq $destination -and -not $copy.Error) -Message 'The lab text file was not copied to DC01.'
            $hash = Invoke-Command -ComputerName $memberPeers[0] -Credential $LabCredential -ArgumentList $destination -ErrorAction Stop -ScriptBlock {
                param($Path)
                (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash
            }
            Assert-Lab -Condition ($hash -eq (Get-FileHash -LiteralPath $source -Algorithm SHA256 -ErrorAction Stop).Hash) -Message 'The remote file differs from the original.'
        }
        finally {
            if (Test-Path -LiteralPath $source) { Remove-Item -LiteralPath $source -Force -ErrorAction Stop }
            Invoke-Command -ComputerName $memberPeers[0] -Credential $LabCredential -ArgumentList $destination -ErrorAction Stop -ScriptBlock {
                param($Path)
                if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop }
            }
        }
    }

    Skip-LabCheck -Command 'Repair-DomainTrust' -Reason 'The member has a working secure channel. No repair is needed.'
    Skip-LabCheck -Command 'Reset-GroupPolicyCache' -Reason 'Deleting the policy cache could interrupt the remaining suites.'
}
