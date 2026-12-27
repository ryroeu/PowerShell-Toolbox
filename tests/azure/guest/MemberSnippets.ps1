#Requires -Version 7.4
# Runs the original scripts in a fresh guest process after the toolbox suites.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or $LabId -cnotmatch '^[a-f0-9]{12}$') {
        throw 'Member snippet checks require SRV01 in the toolbox.test lab.'
    }
    $member = Get-CimInstance -ClassName Win32_ComputerSystem
    if ($member.Domain -ne $DomainName -or $member.DomainRole -ne 3 -or '10.77.0.6' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'Refusing snippet checks on an unexpected member.'
    }
    $peers = @("DC01.$DomainName", "DC02.$DomainName")
    foreach ($server in $peers) {
        $address = if ($server -eq $peers[0]) { '10.77.0.4' } else { '10.77.0.5' }
        $resolved = @(Resolve-DnsName -Name $server -Type A -DnsOnly | Where-Object Type -EQ A | ForEach-Object IPAddress)
        if ($resolved.Count -ne 1 -or $resolved[0] -ne $address) { throw "$server did not resolve to the lab address." }
    }

    $scratch = [IO.Directory]::CreateTempSubdirectory("tbx-$LabId-").FullName
    try {
        # Use exact feature names and only payloads already present on this member.
        Invoke-LabCheck -Command 'WindowsFeatures/GetWinFeatures.ps1' -Test {
            $csv = Join-Path $scratch 'features.csv'
            $features = @(Invoke-SnippetFile -Path 'WindowsFeatures/GetWinFeatures.ps1' -Parameters @{
                Name = 'GPMC', 'RSAT-AD-PowerShell'; OutputPath = $csv
            })
            $saved = @(Import-Csv -LiteralPath $csv)
            Assert-Lab -Condition ($features.Count -eq 2 -and $saved.Count -eq 2) -Message 'The feature query and CSV should have two rows.'
            foreach ($name in 'GPMC', 'RSAT-AD-PowerShell') {
                $row = $features | Where-Object Name -EQ $name
                $copy = $saved | Where-Object Name -EQ $name
                Assert-Lab -Condition ($row.Installed -and $row.DisplayName -and $copy.InstallState -eq 'Installed' -and $copy.DisplayName -eq $row.DisplayName) -Message "Incorrect feature report for $name."
            }
        }

        Invoke-LabCheck -Command 'WindowsFeatures/AddFeature.ps1' -Detail 'Repeat the existing local GPMC installation.' -Test {
            Assert-Lab -Condition (Get-WindowsFeature -Name GPMC).Installed -Message 'GPMC must already be installed.'
            $result = Invoke-SnippetFile -Path 'WindowsFeatures/AddFeature.ps1' -Parameters @{ Name = 'GPMC'; ComputerName = 'localhost' }
            Assert-Lab -Condition ($result.Success -and (Get-WindowsFeature -Name GPMC).Installed) -Message 'GPMC installation did not remain successful.'
        }

        Invoke-LabCheck -Command 'WindowsFeatures/WinFeaturesAdd.ps1' -Detail 'Repeat installation of the provisioned AD module.' -Test {
            Assert-Lab -Condition (Get-WindowsFeature -Name RSAT-AD-PowerShell).Installed -Message 'The AD module must already be installed.'
            $result = Invoke-SnippetFile -Path 'WindowsFeatures/WinFeaturesAdd.ps1' -Parameters @{ Name = 'RSAT-AD-PowerShell' }
            Assert-Lab -Condition ($result.Success -and (Get-WindowsFeature -Name RSAT-AD-PowerShell).Installed) -Message 'Unexpected AD module state.'
        }

        # The snippet includes all subfeatures. Target the leaf component, never its parent File-Services.
        $fileServer = @(Get-WindowsFeature -Name FS-FileServer -ErrorAction SilentlyContinue)
        if ($fileServer.Count -eq 1 -and $fileServer[0].Name -eq 'FS-FileServer' -and
            $fileServer[0].InstallState -in 'Available', 'Installed' -and -not $fileServer[0].SubFeatures) {
            Invoke-LabCheck -Command 'WindowsFeatures/InstallFileServices.ps1' -Detail 'Install FS-FileServer from the local payload on SRV01 without restarting.' -Test {
                $result = Invoke-SnippetFile -Path 'WindowsFeatures/InstallFileServices.ps1' -Parameters @{ Name = 'FS-FileServer'; Restart = $false }
                Assert-Lab -Condition ($result.Success -and "$($result.RestartNeeded)" -eq 'No') -Message 'File Server installation failed or requires a restart.'
                $after = Get-WindowsFeature -Name FS-FileServer -ErrorAction Stop
                Assert-Lab -Condition ($after.Name -eq 'FS-FileServer' -and $after.Installed -and $after.InstallState -eq 'Installed') -Message 'Server Manager did not confirm the File Server installation.'
            }
        }
        else { Skip-LabCheck -Command 'WindowsFeatures/InstallFileServices.ps1' -Reason 'FS-FileServer must be a single leaf component with its payload present locally.' }

        Invoke-LabCheck -Command 'WindowsFeatures/WinFeaturesRemove.ps1' -Detail 'Request removal of an absent feature. Keep the payload.' -Test {
            $before = Get-WindowsFeature -Name Telnet-Client
            Assert-Lab -Condition ($before.Name -eq 'Telnet-Client' -and -not $before.Installed) -Message 'Refusing to remove an installed feature.'
            $result = Invoke-SnippetFile -Path 'WindowsFeatures/WinFeaturesRemove.ps1' -Parameters @{ Name = 'Telnet-Client' }
            $after = Get-WindowsFeature -Name Telnet-Client
            Assert-Lab -Condition ($result.Success -and $after.InstallState -eq $before.InstallState) -Message 'Removal changed the absent feature or payload.'
        }
        Skip-LabCheck -Command 'WindowsFeatures/RSATInstallWin10.ps1' -Reason 'Windows 10 capabilities require a client OS.'

        Invoke-LabCheck -Command 'SystemInventory/GetBIOSInfo.ps1' -Test {
            $local = Invoke-SnippetFile -Path 'SystemInventory/GetBIOSInfo.ps1' -Parameters @{}
            $bios = Get-CimInstance -ClassName Win32_BIOS
            Assert-Lab -Condition ($local.Manufacturer -and $local.SMBIOSBIOSVersion -eq $bios.SMBIOSBIOSVersion -and $local.SerialNumber -eq $bios.SerialNumber) -Message 'Local BIOS details did not match CIM.'
            $remote = Invoke-SnippetFile -Path 'SystemInventory/GetBIOSInfo.ps1' -Parameters @{ ComputerName = $peers[0]; Credential = $LabCredential }
            Assert-Lab -Condition ($remote.Manufacturer -and $remote.SMBIOSBIOSVersion) -Message 'DC01 returned incomplete BIOS information.'
        }

        Invoke-LabCheck -Command 'SystemInventory/GetComputerInfo.ps1' -Test {
            $info = Invoke-SnippetFile -Path 'SystemInventory/GetComputerInfo.ps1' -Parameters @{ TopProcessCount = 3 }
            Assert-Lab -Condition ($info.ComputerName -eq $expectedComputer -and $info.OperatingSystem -like '*Server*2025*' -and $info.OSBuild -eq (Get-CimInstance Win32_OperatingSystem).BuildNumber) -Message 'Unexpected member or Windows build.'
            Assert-Lab -Condition ('10.77.0.6' -in $info.IPAddress.IPAddress -and $info.TopProcessByCpu.Count -eq 3 -and $info.Disk.Count -gt 0 -and $info.Processor.Name) -Message 'The inventory omitted hardware, the member address or the requested process count.'
        }

        Invoke-LabCheck -Command 'SystemInventory/GetDriversAll.ps1' -Test {
            $drivers = @(Invoke-SnippetFile -Path 'SystemInventory/GetDriversAll.ps1' -Parameters @{})
            $native = @(Get-CimInstance -ClassName Win32_PnPSignedDriver)
            Assert-Lab -Condition ($native.Count -gt 0 -and $drivers.Count -eq $native.Count) -Message 'Unexpected driver count.'
            Assert-Lab -Condition (@($drivers | Where-Object { $_.IsSigned -and $_.DriverVersion -and $_.DeviceName }).Count -gt 0) -Message 'Missing signed Windows drivers.'
        }

        Invoke-LabCheck -Command 'SystemInventory/GetDriversUnsigned.ps1' -Test {
            $drivers = @(Invoke-SnippetFile -Path 'SystemInventory/GetDriversUnsigned.ps1' -Parameters @{})
            $native = @(Get-CimInstance -ClassName Win32_PnPSignedDriver | Where-Object IsSigned -EQ $false)
            $differences = @(Compare-Object -ReferenceObject $native -DifferenceObject $drivers -Property DeviceName, DriverVersion, Manufacturer)
            Assert-Lab -Condition ($drivers.Count -eq $native.Count -and $differences.Count -eq 0) -Message 'The unsigned driver report disagrees with CIM.'
        }

        Invoke-LabCheck -Command 'SystemInventory/GetInstalledPrograms.ps1' -Test {
            $programs = @(Invoke-SnippetFile -Path 'SystemInventory/GetInstalledPrograms.ps1' -Parameters @{ IncludeCurrentUser = $true })
            Assert-Lab -Condition ($programs.Count -gt 0) -Message 'No programs were reported on the Azure guest.'
            foreach ($program in $programs) {
                $entry = Get-ItemProperty -LiteralPath $program.PSPath
                Assert-Lab -Condition ($program.Name -and $program.Name -eq $entry.DisplayName -and $program.Version -eq $entry.DisplayVersion -and $program.Vendor -eq $entry.Publisher) -Message 'A program disagrees with its uninstall entry.'
            }
        }

        Invoke-LabCheck -Command 'SystemInventory/GetMoboInfo.ps1' -Test {
            $csv = Join-Path $scratch 'boards.csv'
            $data = Invoke-SnippetFile -Path 'SystemInventory/GetMoboInfo.ps1' -Parameters @{
                ComputerName = $peers; Credential = $LabCredential; As = 'Json'; OutCsv = $csv
            }
            $boards = @($data | ConvertFrom-Json)
            $rows = @(Import-Csv -LiteralPath $csv)
            Assert-Lab -Condition ($boards.Count -eq 2 -and $rows.Count -eq 2) -Message 'The JSON and CSV should both include the two controllers.'
            foreach ($server in $peers) {
                $board = $boards | Where-Object ComputerName -EQ $server
                $saved = $rows | Where-Object ComputerName -EQ $server
                Assert-Lab -Condition (-not $board.Error -and $board.BIOSVersion -and $board.SystemUUID -and $board.SystemUUID -eq $saved.SystemUUID) -Message "Missing or inconsistent hardware report for $server."
            }
        }

        Invoke-LabCheck -Command 'ServicesProcesses/CreateCSVRunningServices.ps1' -Test {
            $csv = Join-Path $scratch 'services.csv'
            $null = Invoke-SnippetFile -Path 'ServicesProcesses/CreateCSVRunningServices.ps1' -Parameters @{ OutputPath = $csv }
            $rows = @(Import-Csv -LiteralPath $csv)
            Assert-Lab -Condition ('WinRM' -in $rows.Name -and 'RpcSs' -in $rows.Name -and -not ($rows | Where-Object Status -NE Running)) -Message 'The CSV omitted a required service or included a stopped one.'
        }

        Invoke-LabCheck -Command 'ServicesProcesses/ServicesExportRunning2HTML.ps1' -Test {
            $html = Join-Path $scratch 'services.html'
            $file = Invoke-SnippetFile -Path 'ServicesProcesses/ServicesExportRunning2HTML.ps1' -Parameters @{
                OutputPath = $html; ComputerName = $peers[0]; Credential = $LabCredential
            }
            $report = Get-Content -LiteralPath $html -Raw
            Assert-Lab -Condition ($file.FullName -eq $html -and $report.Contains($peers[0]) -and $report -match '<td>NTDS</td>' -and $report -match '<td>WinRM</td>') -Message 'The HTML report omitted the requested controller or its services.'
        }

        Invoke-LabCheck -Command 'ServicesProcesses/FindProcessOver20MB.ps1' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ServicesProcesses/FindProcessOver20MB.ps1' -Parameters @{ MinimumMegabytes = 20 })
            Assert-Lab -Condition ($PID -in $rows.Id -and -not ($rows | Where-Object WorkingSetMB -LT 20)) -Message 'The process filter omitted this PowerShell host or included a small process.'
        }

        Invoke-LabCheck -Command 'ServicesProcesses/GetCPUUtilization.ps1' -Test {
            $sample = Invoke-SnippetFile -Path 'ServicesProcesses/GetCPUUtilization.ps1' -Parameters @{ ProcessId = $PID; IntervalSeconds = 0.5 }
            Assert-Lab -Condition ($sample.Id -eq $PID -and $sample.IntervalSeconds -eq 0.5 -and $sample.LogicalProcessorCount -eq [Environment]::ProcessorCount) -Message 'The CPU sample has unexpected identifiers or timing.'
            Assert-Lab -Condition ($null -ne $sample.CPUPercent -and $sample.CPUPercent -ge 0 -and [double]::IsFinite($sample.CPUPercent)) -Message 'The CPU sample is invalid.'
        }

        Invoke-LabCheck -Command 'ServicesProcesses/GetProcessStop.ps1' -Detail 'Stop only a sleeping child created by this check, by PID.' -Test {
            $child = Start-Process -FilePath "$PSHOME\pwsh.exe" -ArgumentList '-NoLogo -NoProfile -NonInteractive -Command "Start-Sleep -Seconds 90"' -PassThru -WindowStyle Hidden
            try {
                Assert-Lab -Condition ($child.Id -ne $PID -and -not $child.HasExited) -Message 'The disposable process was not running.'
                $null = Invoke-SnippetFile -Path 'ServicesProcesses/GetProcessStop.ps1' -Parameters @{ Id = $child.Id }
                Assert-Lab -Condition ($child.WaitForExit(5000)) -Message 'The test child remained running.'
            }
            finally {
                if (-not $child.HasExited) { $child.Kill() }
                $child.Dispose()
            }
        }

        Invoke-LabCheck -Command 'ServicesProcesses/GetServiceStatus.ps1' -Test {
            $services = @(Invoke-SnippetFile -Path 'ServicesProcesses/GetServiceStatus.ps1' -Parameters @{
                Name = 'NTDS', 'WinRM'; ComputerName = $peers[1]
            })
            Assert-Lab -Condition ($services.Count -eq 2 -and 'NTDS' -in $services.Name -and 'WinRM' -in $services.Name) -Message 'Missing a requested controller service.'
            foreach ($service in $services) {
                Assert-Lab -Condition ($service.MachineName -eq $peers[1] -and "$($service.Status)" -eq 'Running') -Message 'Unexpected controller service state or host.'
            }
        }

        Invoke-LabCheck -Command 'ServicesProcesses/ServiceAccountUsage.ps1' -Detail 'Verify exclusion of built-in service accounts.' -Test {
            $builtIn = Get-CimInstance -ClassName Win32_Service -Filter "Name='WinRM'"
            Assert-Lab -Condition (($builtIn.StartName -replace '\s') -eq 'NTAUTHORITY\NetworkService') -Message 'Expected WinRM to run as Network Service.'
            $rows = @(Invoke-SnippetFile -Path 'ServicesProcesses/ServiceAccountUsage.ps1' -Parameters @{ Account = 'S-1-5-20' })
            Assert-Lab -Condition ($rows.Count -eq 0) -Message 'The built-in Network Service account should be excluded.'
        }

        Invoke-LabCheck -Command 'ServicesProcesses/ServiceStart.ps1' -Detail 'Idempotent start on an already running service.' -Test {
            Assert-Lab -Condition ((Get-Service -Name WinRM).Status -eq 'Running') -Message 'Expected WinRM to be running before the check.'
            $status = Invoke-SnippetFile -Path 'ServicesProcesses/ServiceStart.ps1' -Parameters @{ Name = 'WinRM' }
            Assert-Lab -Condition ($status.Name -eq 'WinRM' -and $status.Status -eq 'Running') -Message 'WinRM did not remain running.'
        }

        Invoke-LabCheck -Command 'ServicesProcesses/ServiceStop.ps1' -Detail 'Idempotent stop on a disabled, already stopped service.' -Test {
            $disabled = Get-Service -ErrorAction SilentlyContinue | Where-Object {
                $_.Status -eq 'Stopped' -and $_.StartType -eq 'Disabled' -and $_.Name -match '^[A-Za-z0-9_-]+$'
            } | Select-Object -First 1
            Assert-Lab -Condition ($null -ne $disabled) -Message 'No disabled and stopped service was available.'
            $status = Invoke-SnippetFile -Path 'ServicesProcesses/ServiceStop.ps1' -Parameters @{ Name = $disabled.Name }
            Assert-Lab -Condition ($status.Name -eq $disabled.Name -and $status.Status -eq 'Stopped' -and $status.StartType -eq 'Disabled') -Message 'Unexpected state for the disabled service.'
        }

        Invoke-LabCheck -Command 'ServicesProcesses/StopAllNondefaultWinSvc.ps1' -Detail 'Inspect one service with the default reporting mode only.' -Test {
            $rows = @(Invoke-SnippetFile -Path 'ServicesProcesses/StopAllNondefaultWinSvc.ps1' -Parameters @{ Name = 'WinRM', 'WinRM' })
            Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].Name -eq 'WinRM' -and $rows[0].Status -eq 'Running' -and (Get-Service -Name WinRM).Status -eq 'Running') -Message 'The report did not deduplicate the running service.'
        }

        Invoke-LabCheck -Command 'RemoteManagement/NewPSSession.ps1' -Test {
            $session = Invoke-SnippetFile -Path 'RemoteManagement/NewPSSession.ps1' -Parameters @{ ComputerName = $peers[0]; Credential = $LabCredential }
            try {
                Assert-Lab -Condition ($session.State -eq 'Opened' -and (Invoke-Command -Session $session -ScriptBlock { $env:COMPUTERNAME }) -eq 'DC01') -Message 'The session did not reach DC01.'
            }
            finally { if ($session) { Remove-PSSession -Session $session } }
        }

        Invoke-LabCheck -Command 'RemoteManagement/RemoteFramework.ps1' -Test {
            $existing = @(Get-PSSession | ForEach-Object InstanceId)
            $rows = @(Invoke-SnippetFile -Path 'RemoteManagement/RemoteFramework.ps1' -Parameters @{
                ComputerName = $peers; Credential = $LabCredential; ThrottleLimit = 2; ArgumentList = @($LabId)
                ScriptBlock = { param($Marker) [pscustomobject]@{ Computer = $env:COMPUTERNAME; Marker = $Marker } }
            })
            Assert-Lab -Condition ($rows.Count -eq 2 -and 'DC01' -in $rows.Computer -and 'DC02' -in $rows.Computer -and -not ($rows | Where-Object Marker -NE $LabId)) -Message 'The two remote results did not carry the lab marker.'
            Assert-Lab -Condition (@(Get-PSSession | Where-Object InstanceId -NotIn $existing).Count -eq 0) -Message 'The framework left an open session.'
        }

        Invoke-LabCheck -Command 'RemoteManagement/WinRMQuery.ps1' -Test {
            $listeners = @(Invoke-SnippetFile -Path 'RemoteManagement/WinRMQuery.ps1' -Parameters @{ ComputerName = $peers[1]; Credential = $LabCredential })
            $enabled = @($listeners | Where-Object { $_.Transport -eq 'HTTP' -and $_.Port -eq 5985 -and "$($_.Enabled)" -eq 'true' })
            Assert-Lab -Condition ($enabled.Count -gt 0) -Message 'DC02 did not report its enabled HTTP listener.'
        }

        Invoke-LabCheck -Command 'RemoteManagement/FileCopy2RemotePC.ps1' -Test {
            $list = Join-Path $scratch 'targets.txt'
            $source = Join-Path $scratch 'source.txt'
            $target = "C:\Windows\Temp\tbx-$LabId-$([guid]::NewGuid()).txt"
            Set-Content -LiteralPath $list -Value @('# One lab peer', '', $peers[0])
            Set-Content -LiteralPath $source -Value "Copy from SRV01 for $LabId"
            $remote = @{ ComputerName = $peers[0]; Credential = $LabCredential; ArgumentList = @($target) }
            $exists = Invoke-Command @remote -ScriptBlock { param($Path) Test-Path -LiteralPath $Path }
            Assert-Lab -Condition ($exists -eq $false) -Message 'Refusing to overwrite an existing file.'
            try {
                $null = Invoke-SnippetFile -Path 'RemoteManagement/FileCopy2RemotePC.ps1' -Parameters @{
                    ComputerListPath = $list; SourcePath = $source; DestinationPath = $target
                }
                $hash = Invoke-Command @remote -ScriptBlock { param($Path) (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
                Assert-Lab -Condition ($hash -eq (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash) -Message 'The remote file differs from the original.'
            }
            finally {
                Invoke-Command @remote -ScriptBlock {
                    param($Path)
                    if (Test-Path -LiteralPath $Path -PathType Leaf) { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop }
                }
            }
        }

        Invoke-LabCheck -Command 'RemoteManagement/NewDescriptionRemote.ps1' -Detail 'Set a temporary description on DC01 and restore the original.' -Test {
            $session = New-CimSession -ComputerName $peers[0] -Credential $LabCredential
            try {
                $os = Get-CimInstance -CimSession $session -ClassName Win32_OperatingSystem
                Assert-Lab -Condition ($os.CSName -eq 'DC01') -Message 'The description target is not DC01.'
                $original = [string]$os.Description
                $marker = "Toolbox $LabId"
                try {
                    $null = Invoke-SnippetFile -Path 'RemoteManagement/NewDescriptionRemote.ps1' -Parameters @{
                        ComputerName = $peers[0]; Credential = $LabCredential; Description = $marker
                    }
                    $readback = Get-CimInstance -CimSession $session -ClassName Win32_OperatingSystem
                    Assert-Lab -Condition ($readback.Description -ceq $marker) -Message 'The temporary description was not applied.'
                }
                finally {
                    $current = Get-CimInstance -CimSession $session -ClassName Win32_OperatingSystem
                    if ($current.Description -ceq $marker) {
                        Set-CimInstance -CimSession $session -InputObject $current -Property @{ Description = $original }
                    }
                    $restored = Get-CimInstance -CimSession $session -ClassName Win32_OperatingSystem
                    Assert-Lab -Condition ([string]$restored.Description -ceq $original) -Message 'The original description was not restored.'
                }
            }
            finally { Remove-CimSession -CimSession $session }
        }

        Invoke-LabCheck -Command 'RemoteManagement/SetTimeZoneRemotely.ps1' -Detail 'Reapply the current time zone on DC02 only.' -Test {
            $remote = @{ ComputerName = $peers[1]; Credential = $LabCredential }
            $zone = Invoke-Command @remote -ScriptBlock { (Get-TimeZone).Id }
            Assert-Lab -Condition (-not [string]::IsNullOrWhiteSpace($zone)) -Message 'Cannot determine the existing time zone.'
            $reported = Invoke-SnippetFile -Path 'RemoteManagement/SetTimeZoneRemotely.ps1' -Parameters @{
                ComputerName = $peers[1]; Credential = $LabCredential; TimeZoneId = $zone
            }
            $after = Invoke-Command @remote -ScriptBlock { (Get-TimeZone).Id }
            Assert-Lab -Condition ($reported.Id -eq $zone -and $after -eq $zone) -Message 'DC02 did not retain its time zone.'
        }

        Invoke-LabCheck -Command 'RemoteManagement/WinCleanupRemote.ps1' -Detail 'Exercise remoting with all deletion options disabled.' -Test {
            $result = Invoke-SnippetFile -Path 'RemoteManagement/WinCleanupRemote.ps1' -Parameters @{
                ComputerName = $peers[0]; Credential = $LabCredential; SkipWindowsTemp = $true
            }
            Assert-Lab -Condition ($result.ComputerName -eq 'DC01' -and $result.RemovedItems -eq 0 -and -not $result.Errors) -Message 'Cleanup should have returned zero changes and no errors.'
        }

        $ssh = $null
        if (Get-Command Get-WindowsCapability -ErrorAction SilentlyContinue) {
            $ssh = Get-WindowsCapability -Online -Name 'OpenSSH.Client*' -ErrorAction SilentlyContinue | Select-Object -First 1
        }
        if ($ssh.State -eq 'Installed') {
            Invoke-LabCheck -Command 'RemoteManagement/SSHConfigClient.ps1' -Detail 'Inspect the existing client only.' -Test {
                $capability = Invoke-SnippetFile -Path 'RemoteManagement/SSHConfigClient.ps1' -Parameters @{}
                Assert-Lab -Condition ($capability.Name -eq $ssh.Name -and $capability.State -eq 'Installed') -Message 'The existing OpenSSH client was not reported.'
            }
        }
        else { Skip-LabCheck -Command 'RemoteManagement/SSHConfigClient.ps1' -Reason 'The client is not preinstalled. Avoid a capability download.' }
        Skip-LabCheck -Command 'RemoteManagement/SSHConfigServer.ps1' -Reason 'Do not expose an additional remote access service.'
        Skip-LabCheck -Command 'RemoteManagement/InstallPSRemoting.ps1' -Reason 'Replaces WinRM endpoint registrations and restarts the service.'
        Skip-LabCheck -Command 'RemoteManagement/PSConfigClient.ps1' -Reason 'Reconfigures the remoting endpoints used by the lab.'
        Skip-LabCheck -Command 'RemoteManagement/PSConfigServer.ps1' -Reason 'Reconfigures the remoting endpoints used by the lab.'
        Skip-LabCheck -Command 'RemoteManagement/RDPEnable.ps1' -Reason 'Would open Remote Desktop firewall rules.'
        Skip-LabCheck -Command 'RemoteManagement/RDPDisable.ps1' -Reason 'Would change Remote Desktop access and firewall rules.'
        Skip-LabCheck -Command 'RemoteManagement/RemoteTerminate.ps1' -Reason 'The remote script terminates every process matching a name. It cannot target one owned PID.'

        Invoke-LabCheck -Command 'MonitoringDiagnostics/CHKDSKlog.ps1' -Detail 'Compare with existing events only. No disk check is scheduled.' -Test {
            $file = Join-Path $scratch 'chkdsk.txt'
            $filter = "*[System[Provider[@Name='Chkdsk'] or (EventID=1001 and Provider[@Name='Wininit' or @Name='Microsoft-Windows-Wininit'])]]"
            try { $expected = @(Get-WinEvent -LogName Application -FilterXPath $filter -MaxEvents 3 -ErrorAction Stop) }
            catch {
                if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw }
                $expected = @()
            }
            $rows = @(Invoke-SnippetFile -Path 'MonitoringDiagnostics/CHKDSKlog.ps1' -Parameters @{ OutputPath = $file; Newest = 3 })
            Assert-Lab -Condition ($rows.Count -eq $expected.Count -and ($rows.RecordId -join ',') -eq ($expected.RecordId -join ',')) -Message 'The CHKDSK results disagree with the Application log.'
            if ($expected.Count) { Assert-Lab -Condition ((Get-Item -LiteralPath $file).Length -gt 0) -Message 'The CHKDSK report was empty.' }
            else { Assert-Lab -Condition (-not (Test-Path -LiteralPath $file)) -Message 'The script wrote a report despite finding no events.' }
        }

        Invoke-LabCheck -Command 'MonitoringDiagnostics/EventLogsExport.ps1' -Test {
            $export = Invoke-SnippetFile -Path 'MonitoringDiagnostics/EventLogsExport.ps1' -Parameters @{
                ComputerName = $peers[0]; Credential = $LabCredential; LogName = 'Application'
                RemoteDirectory = 'C:\Windows\Temp'; DestinationDirectory = $scratch
            }
            Assert-Lab -Condition ($export.DirectoryName -eq $scratch -and $export.Extension -eq '.evtx' -and $export.Length -gt 0) -Message 'No event archive was exported to the temporary folder.'
            $firstEvent = Get-WinEvent -Path $export.FullName -MaxEvents 1
            Assert-Lab -Condition ($firstEvent.LogName -eq 'Application' -and $firstEvent.MachineName -in 'DC01', $peers[0]) -Message 'The exported event came from the wrong machine or log.'
            $exists = Invoke-Command -ComputerName $peers[0] -Credential $LabCredential -ArgumentList $export.Name -ScriptBlock {
                param($Name)
                Test-Path -LiteralPath (Join-Path 'C:\Windows\Temp' $Name)
            }
            Assert-Lab -Condition ($exists -eq $false) -Message 'The remote temporary event archive was retained.'
        }

        Invoke-LabCheck -Command 'MonitoringDiagnostics/GetStabilityScore.ps1' -Detail 'Verify a recent sample or the explicit no-data error on a fresh VM.' -Test {
            $metrics = @(Get-CimInstance -ClassName Win32_ReliabilityStabilityMetrics | Sort-Object TimeGenerated -Descending | Select-Object -First 3)
            try { $result = Invoke-SnippetFile -Path 'MonitoringDiagnostics/GetStabilityScore.ps1' -Parameters @{ Count = 3 } }
            catch {
                if ($metrics.Count) { throw }
                Assert-Lab -Condition ($_.Exception.Message -like '*No reliability stability metrics were returned*') -Message 'Unexpected error for an empty reliability history.'
                return
            }
            $mean = ($metrics | Measure-Object -Property SystemStabilityIndex -Average).Average
            Assert-Lab -Condition ($metrics.Count -gt 0 -and $result.SampleCount -eq $metrics.Count -and $result.Average -eq [math]::Round($mean, 2)) -Message 'The reported reliability sample count or average is incorrect.'
            Assert-Lab -Condition ($result.Latest -eq $metrics[0].SystemStabilityIndex -and $result.LatestDate -eq $metrics[0].TimeGenerated) -Message 'The most recent reliability sample is incorrect.'
        }

        Invoke-LabCheck -Command 'MonitoringDiagnostics/PendingRebootCheck.ps1' -Test {
            $checks = @(Invoke-SnippetFile -Path 'MonitoringDiagnostics/PendingRebootCheck.ps1' -Parameters @{
                ComputerName = @('localhost') + $peers; Credential = $LabCredential; IncludeFileRename = $true
            })
            foreach ($computer in @($expectedComputer) + $peers) {
                $rows = @($checks | Where-Object ComputerName -EQ $computer)
                Assert-Lab -Condition ($rows.Count -eq 1 -and $rows[0].LastBootTime -and -not $rows[0].Error) -Message "Missing reboot evidence for $computer."
                Assert-Lab -Condition ($rows[0].RebootPending -eq (@($rows[0].Reason).Count -gt 0) -and $rows[0].PendingFileRenames -ge 0) -Message "Inconsistent reboot reasons for $computer."
            }
        }

        Invoke-LabCheck -Command 'MonitoringDiagnostics/SetDiskSpaceAlarm.ps1' -Detail 'Verify the healthy branch with zero thresholds and no SMTP delivery.' -Test {
            $disks = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType = 3')
            Assert-Lab -Condition ($disks.Count -gt 0 -and -not ($disks | Where-Object { $null -eq $_.FreeSpace })) -Message 'Expected measurable free space on the fixed disks.'
            $rows = @(Invoke-SnippetFile -Path 'MonitoringDiagnostics/SetDiskSpaceAlarm.ps1' -Parameters @{
                SystemDriveThresholdGB = 0; OtherDriveThresholdGB = 0
                SmtpServer = '127.0.0.1'; From = 'sender@toolbox.test'; To = 'recipient@toolbox.test'
            })
            Assert-Lab -Condition ($rows.Count -eq 0) -Message 'Zero thresholds should not produce an alarm.'
        }

        Invoke-LabCheck -Command 'MonitoringDiagnostics/TestWebService.ps1' -Detail 'One HEAD request to a temporary loopback HTTP endpoint.' -Test {
            $listener = [Net.HttpListener]::new()
            $worker = [powershell]::Create()
            try {
                $url = "http://127.0.0.1:$(Get-Random -Minimum 30000 -Maximum 45000)/$LabId/"
                $listener.Prefixes.Add($url)
                $listener.Start()
                $null = $worker.AddScript({
                    param($Server)
                    $context = $Server.GetContext()
                    $method = $context.Request.HttpMethod
                    $context.Response.StatusCode = 204
                    $context.Response.Close()
                    $method
                }).AddArgument($listener)
                $pending = $worker.BeginInvoke()
                $response = Invoke-SnippetFile -Path 'MonitoringDiagnostics/TestWebService.ps1' -Parameters @{ Uri = $url; TimeoutSeconds = 10 }
                Assert-Lab -Condition ($response.IsReachable -and $response.StatusCode -eq 204 -and $response.Uri.AbsoluteUri -eq $url -and -not $response.ErrorMessage) -Message 'The loopback service did not return HTTP 204.'
                Assert-Lab -Condition ($pending.AsyncWaitHandle.WaitOne(3000) -and $worker.EndInvoke($pending)[0] -eq 'HEAD') -Message 'The local endpoint did not receive a HEAD request.'
            }
            finally {
                $listener.Close()
                $worker.Dispose()
            }
        }
        Skip-LabCheck -Command 'MonitoringDiagnostics/ClearEventLogs.ps1' -Reason 'Preserve the guest event logs for diagnosis.'
        Skip-LabCheck -Command 'MonitoringDiagnostics/SendEmail_nonM365.ps1' -Reason 'The lab has no authorized SMTP delivery target.'
    }
    finally { Remove-Item -LiteralPath $scratch -Recurse -Force }
}
