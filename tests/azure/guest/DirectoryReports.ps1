#Requires -Version 7.4
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'DC01'
    Assert-LabGuest -ComputerName $expectedComputer
    $server = 'DC01.toolbox.test'
    $partition = 'DC=toolbox,DC=test'
    $directory = Get-ADRootDSE -Server localhost
    $peers = @(Get-ADDomainController -Server localhost -Filter *)
    if ($DomainName -ne 'toolbox.test' -or $directory.defaultNamingContext -ne $partition -or
        $directory.rootDomainNamingContext -ne $partition -or $directory.dnsHostName -ne $server -or
        $peers.Count -ne 2 -or $server -notin $peers.HostName -or 'DC02.toolbox.test' -notin $peers.HostName -or
        '10.77.0.4' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'Expected the disposable two-controller domain on DC01.'
    }

    Invoke-LabCheck -Command 'Get-DomainControllerHealth' -Detail 'Both controllers, advertised roles, DNS, ports, replication, time and event checks.' -Test {
        $health = @(Get-DomainControllerHealth -Server $server -Hours 1)
        Assert-Lab ($health.Count -eq 2) 'Expected two health rows.'
        foreach ($peer in $peers) {
            $row = $health | Where-Object HostName -EQ $peer.HostName
            Assert-Lab ($row.Site -eq $peer.Site -and $row.Roles -eq ($peer.OperationMasterRoles -join ', ')) 'Controller site or role mismatch.'
            Assert-Lab ($row.DNS -eq 'OK' -and $row.Ports -eq 'OK' -and $row.Replication -eq 'OK' -and
                $row.Time -eq 'OK' -and $row.Events -in 'OK','Warning') "Unexpected checks for $($peer.Name). $($row.Details)"
        }
    }

    Invoke-LabCheck -Command 'Backup-GroupPolicy' -Detail 'Verified all-policy and single-policy manifests against backup IDs and backed-up policy files.' -Test {
        $scratch = [IO.Directory]::CreateTempSubdirectory("Backup-$LabId-")
        try {
            $options = @{ Server = $server; Domain = $DomainName }
            $policies = @(Get-GPO @options -All)
            $all = @(Backup-GroupPolicy @options -DestinationPath $scratch.FullName)
            $single = @(Backup-GroupPolicy @options -DestinationPath $scratch.FullName -Name 'Default Domain Policy')
            Assert-Lab ($all.Count -eq $policies.Count -and $all.Count -ge 2 -and $single.Count -eq 1 -and
                $single[0].Name -eq 'Default Domain Policy' -and $single[0].Folder -ne $all[0].Folder) 'Incorrect backup scope.'
            foreach ($record in $all + $single) {
                Assert-Lab ($record.Status -eq 'Backed up' -and $record.GpoId -in $policies.Id) "Backup failed. $($record.Error)"
                $saved = @(Get-Content -LiteralPath $record.Manifest -Raw | ConvertFrom-Json | Where-Object BackupId -EQ $record.BackupId)
                Assert-Lab ($saved.Count -eq 1 -and $saved[0].GpoId -eq $record.GpoId) 'Missing or inconsistent backup manifest.'
                $folder = Join-Path $record.Folder ([guid]$record.BackupId).ToString('B')
                Assert-Lab ((Get-Item -LiteralPath (Join-Path $folder 'backup.xml')).Length -gt 0) 'Missing GPO backup data.'
            }
        }
        finally { Remove-Item -LiteralPath $scratch.FullName -Recurse -Force }
    }

    Invoke-LabCheck -Command 'Get-InactiveDirectoryComputer' -Detail 'A new disabled computer with no logons is visible only at zero days. Both controllers were excluded.' -Test {
        $name = "PC$LabId"
        $unit = New-ADOrganizationalUnit -Name "Computers-$LabId" -Path $partition -ProtectedFromAccidentalDeletion:$false -PassThru -Server $server
        $computer = $null
        try {
            $computer = New-ADComputer -Name $name -Path $unit.DistinguishedName -Enabled:$false -Server $server -PassThru
            $scope = @{ Server = $server; SearchBase = $unit.DistinguishedName }
            $inventory = @(Get-InactiveDirectoryComputer @scope -Days 0)
            Assert-Lab ($inventory.Count -eq 1 -and $inventory[0].DistinguishedName -eq $computer.DistinguishedName -and
                -not $inventory[0].Enabled -and $inventory[0].Status -eq 'No logon recorded') 'Incorrect newly created computer inventory.'
            Assert-Lab (@(Get-InactiveDirectoryComputer @scope -Days 1).Count -eq 0) 'A new computer was classified as inactive.'
            $domainRows = @(Get-InactiveDirectoryComputer -Server $server -Days 0)
            Assert-Lab ('DC01' -notin $domainRows.ComputerName -and 'DC02' -notin $domainRows.ComputerName -and
                $name -in $domainRows.ComputerName) 'Incorrect domain controller exclusion.'
        }
        finally {
            if ($computer) { Remove-ADComputer -Identity $computer.ObjectGUID -Server $server -Confirm:$false }
            Remove-ADOrganizationalUnit -Identity $unit.ObjectGUID -Server $server -Confirm:$false
        }
    }
}
