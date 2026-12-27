#Requires -Version 7.4
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    $server = Get-CimInstance Win32_ComputerSystem
    if ($server.Domain -ne 'toolbox.test' -or $server.DomainRole -ne 3 -or '10.77.0.6' -notin (Get-NetIPAddress).IPAddress) {
        throw 'Unexpected lab member.'
    }
    Invoke-LabCheck -Command 'ActiveDirectory/ComputerTrustRelationship.ps1' -Detail 'Verified secure channels. No repair requested.' -Test {
        foreach ($dc in 'DC01.toolbox.test', 'DC02.toolbox.test') {
            $trust = Invoke-SnippetFile -Path 'ActiveDirectory/ComputerTrustRelationship.ps1' -Parameters @{ Server = $dc }
            Assert-Lab ($trust -eq $true) "Member secure channel failed on $dc."
        }
    }
    $registry = 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName'
    Invoke-LabCheck -Command 'SystemConfiguration/GetRegistryKey.ps1' -Test {
        $value = Invoke-SnippetFile -Path 'SystemConfiguration/GetRegistryKey.ps1' -Parameters @{ Path = $registry; Name = 'ComputerName' }
        Assert-Lab ($value -eq $expectedComputer) 'Unexpected registered computer name.'
    }
    Invoke-LabCheck -Command 'SystemConfiguration/GetRegistryKeyValue.ps1' -Test {
        $value = Invoke-SnippetFile -Path 'SystemConfiguration/GetRegistryKeyValue.ps1' -Parameters @{ Path = $registry; Name = 'ComputerName'; ExpectedValue = $expectedComputer }
        Assert-Lab ($value.Matches -and $value.ActualValue -eq $expectedComputer) 'The registry comparison was incorrect.'
    }
    Invoke-LabCheck -Command 'UserManagement/LocalAdminQuery.ps1' -Test {
        $user = Invoke-SnippetFile -Path 'UserManagement/LocalAdminQuery.ps1'
        Assert-Lab ($user.Identity -eq $LabCredential.UserName -and $user.IsAdministrator -and $user.IsElevated) 'Unexpected lab token.'
    }
    Invoke-LabCheck -Command 'PowerShell/NewAlias4ServerManager.ps1' -Test {
        $aliasName = "ServerManager$LabId"
        $aliasInfo = Invoke-SnippetFile -Path 'PowerShell/NewAlias4ServerManager.ps1' -Parameters @{ Name = $aliasName }
        Assert-Lab ($aliasInfo.Name -eq $aliasName -and $aliasInfo.Definition -eq "$env:SystemRoot\System32\ServerManager.exe") 'Alias did not point to Server Manager.'
    }
    Invoke-LabCheck -Command 'WindowsUpdate/GetUpdateHistory.ps1' -Test {
        $installed = @(Get-HotFix)
        $rows = @(Invoke-SnippetFile -Path 'WindowsUpdate/GetUpdateHistory.ps1')
        Assert-Lab ($rows.Count -eq $installed.Count -and -not @($rows | Where-Object HotFixID -NotIn $installed.HotFixID).Count) 'Update history differed from the local inventory.'
    }
    $hotfix = Get-HotFix | Select-Object -First 1
    if ($hotfix) {
        Invoke-LabCheck -Command 'WindowsUpdate/HotfixSearch.ps1' -Test {
            $found = @(Invoke-SnippetFile -Path 'WindowsUpdate/HotfixSearch.ps1' -Parameters @{ Id = $hotfix.HotFixID })
            Assert-Lab ($found.Count -ge 1 -and $found[0].HotFixID -eq $hotfix.HotFixID) 'A known installed hotfix was missing.'
        }
    }
    else { Skip-LabCheck -Command 'WindowsUpdate/HotfixSearch.ps1' -Reason 'No installed hotfix to search for.' }
    Invoke-LabCheck -Command 'Database/GetSQLVersion.ps1' -Detail 'Verified the no-instance path on a fresh member.' -Test {
        Assert-Lab (-not (Test-Path 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL')) 'Unexpected SQL Server installation.'
        $instances = @(Invoke-SnippetFile -Path 'Database/GetSQLVersion.ps1')
        Assert-Lab ($instances.Count -eq 0) 'Reported a nonexistent SQL Server instance.'
    }
    Invoke-LabCheck -Command 'Networking/GetEthernetMac4Windows.ps1' -Test {
        $index = (Get-NetIPAddress -IPAddress '10.77.0.6').InterfaceIndex
        $expected = (Get-NetAdapter -InterfaceIndex $index).MacAddress
        $rows = @(Invoke-SnippetFile -Path 'Networking/GetEthernetMac4Windows.ps1')
        Assert-Lab ($expected -and $expected -in $rows.MacAddress) 'Missing member NIC.'
    }
    Invoke-LabCheck -Command 'MultiOS/DNSInfo.ps1' -Test {
        $rows = @(Invoke-SnippetFile -Path 'MultiOS/DNSInfo.ps1')
        Assert-Lab ('10.77.0.4' -in $rows.ServerAddress -and 'Windows' -in $rows.Platform) 'Domain DNS missing.'
    }
    Invoke-LabCheck -Command 'MultiOS/GetDiskPartInfo.ps1' -Test {
        $rows = @(Invoke-SnippetFile -Path 'MultiOS/GetDiskPartInfo.ps1')
        Assert-Lab ('Windows' -in $rows.Platform -and ($rows.AccessPath -join ' ') -match 'C:') 'OS partition missing.'
    }
    Invoke-LabCheck -Command 'MultiOS/GetIPAddresses.ps1' -Test {
        $rows = @(Invoke-SnippetFile -Path 'MultiOS/GetIPAddresses.ps1' -Parameters @{ AddressFamily = 'IPv4' })
        Assert-Lab ('10.77.0.6' -in $rows.IPAddress -and 'IPv6' -notin $rows.AddressFamily) 'Address filtering failed.'
    }
    Invoke-LabCheck -Command 'MultiOS/GetRunningServices.ps1' -Test {
        $rows = @(Invoke-SnippetFile -Path 'MultiOS/GetRunningServices.ps1')
        Assert-Lab ('WinRM' -in $rows.Name -and 'Running' -in $rows.Status) 'WinRM missing.'
    }
    Invoke-LabCheck -Command 'MultiOS/GetRunningProcess.ps1' -Test {
        $rows = @(Invoke-SnippetFile -Path 'MultiOS/GetRunningProcess.ps1' -Parameters @{ Name = 'pwsh' })
        Assert-Lab ($PID -in $rows.Id -and -not ($rows | Where-Object ProcessName -NE 'pwsh')) 'Guest runner process missing or wrong filter.'
    }
    Invoke-LabCheck -Command 'MultiOS/GetProcessOver1MB.ps1' -Test {
        $rows = @(Invoke-SnippetFile -Path 'MultiOS/GetProcessOver1MB.ps1')
        Assert-Lab ($PID -in $rows.Id -and -not ($rows | Where-Object WorkingSetMB -LT 1)) 'Incorrect process threshold.'
    }
    Invoke-LabCheck -Command 'MultiOS/GetRebootStatus.ps1' -Test {
        $row = Invoke-SnippetFile -Path 'MultiOS/GetRebootStatus.ps1'
        Assert-Lab ($row.Platform -eq 'Windows' -and $row.Uptime.TotalDays -lt 1 -and -not $row.RebootRequired) 'Unexpected uptime.'
    }
    Invoke-LabCheck -Command 'MultiOS/HardwareAudit.ps1' -Test {
        $row = Invoke-SnippetFile -Path 'MultiOS/HardwareAudit.ps1'
        Assert-Lab ($row.ComputerName -eq $expectedComputer -and $row.LogicalProcessorCount -eq 2 -and $row.TotalMemoryGB -gt 6) 'Unexpected guest specifications.'
    }
    Invoke-LabCheck -Command 'Security/SecureBootCertStatus.ps1' -Test {
        $row = Invoke-SnippetFile -Path 'Security/SecureBootCertStatus.ps1'
        Assert-Lab ($row.ComputerName -eq $expectedComputer -and $row.Status -and -not $row.Error) 'Missing Secure Boot certificate report.'
    }
    Invoke-LabCheck -Command 'Security/SecurityLoggingCheck.ps1' -Test {
        $rows = @(Invoke-SnippetFile -Path 'Security/SecurityLoggingCheck.ps1')
        Assert-Lab ('Security log size' -in $rows.Check -and 'Windows Event Forwarding' -in $rows.Check) 'Missing event log checks.'
    }
}
