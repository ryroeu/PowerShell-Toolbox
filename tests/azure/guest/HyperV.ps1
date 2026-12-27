#Requires -Version 7.4
# This suite runs only after the nested host has restarted. Its fixtures leave with the disposable host.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or
        $LabId -cnotmatch '^[a-f0-9]{12}$' -or (Get-CimInstance Win32_ComputerSystem).Domain -ne $DomainName) {
        throw 'Hyper-V checks require the disposable SRV01 member.'
    }
    if ((Get-Service -Name vmms).Status -ne 'Running' -or @(Get-VM).Count) {
        throw 'The lab requires a running Hyper-V service and an empty host.'
    }

    $folder = "C:\ToolboxHyperV-$LabId"
    $switchName = "Private-$LabId"
    $blankName = "Blank-$LabId"
    $copyName = "Copy-$LabId"
    $blankPath = Join-Path $folder "$blankName.vhdx"
    $copyPath = Join-Path $folder "$copyName.vhdx"
    $template = Join-Path $folder 'Template.vhdx'
    $checkpoint = "BeforePatch-$LabId"
    if ((Test-Path -LiteralPath $folder) -or (Get-VMSwitch | Where-Object Name -EQ $switchName)) {
        throw 'Refusing to reuse existing Hyper-V fixtures.'
    }
    $null = New-Item -ItemType Directory -Path $folder
    $null = New-VMSwitch -Name $switchName -SwitchType Private
    $null = New-VHD -Path $template -Dynamic -SizeBytes 24GB
    $originalHash = (Get-FileHash -LiteralPath $template).Hash

    Invoke-LabCheck -Command 'New-VirtualMachine' -Detail 'Two powered-off Gen 2 VMs. Verified dynamic disk, private template copy, role defaults, overrides and Secure Boot. No guest OS.' -Test {
        $blank = New-VirtualMachine -VMName $blankName -VhdFolder $folder -DiskSizeGB 20 -MemoryGB 1 -Processors 1
        $clone = New-VirtualMachine -VMName $copyName -VhdFolder $folder -Role SQLServer -Processors 1 -TemplateVhdPath $template -SwitchName $switchName
        $vm = Get-VM -Name $copyName
        Assert-Lab ($blank.Disk -eq $blankPath -and (Get-VHD -Path $blankPath).Size -eq 20GB) 'The new blank disk has the wrong location or size.'
        Assert-Lab ($clone.Disk -eq $copyPath -and (Get-VMHardDiskDrive -VM $vm).Path -eq $copyPath -and
            (Get-VHD -Path $copyPath).Size -eq 24GB -and (Get-FileHash -LiteralPath $template).Hash -eq $originalHash) 'The template was modified or not copied independently.'
        Assert-Lab ($vm.Generation -eq 2 -and $vm.State -eq 'Off' -and $vm.ProcessorCount -eq 1 -and $vm.MemoryStartup -eq 8GB -and
            $vm.DynamicMemoryEnabled -and (Get-VMFirmware -VM $vm).SecureBoot -eq 'On') 'The role, CPU override or firmware setting was not applied.'
    }

    Invoke-LabCheck -Command 'Add-VirtualNetworkAdapter' -Detail 'Verified a second adapter attached only to a private switch.' -Test {
        $result = @(Add-VirtualNetworkAdapter -VMName $copyName -SwitchName $switchName -AdapterName 'LabAdapter')
        $nic = Get-VMNetworkAdapter -VMName $copyName -Name 'LabAdapter'
        Assert-Lab ($result.Count -eq 2 -and $result.Name -contains 'LabAdapter' -and $nic.SwitchName -eq $switchName) 'The private VM adapter is missing.'
    }

    Invoke-LabCheck -Command 'New-VirtualCheckpoint' -Detail 'Created one named checkpoint on the powered-off blank VM.' -Test {
        $result = @(New-VirtualCheckpoint -VMName $blankName -CheckpointName $checkpoint)
        Assert-Lab ($result.Count -eq 1 -and $result[0].Name -eq $checkpoint -and
            (Get-VMSnapshot -VMName $blankName).Name -eq $checkpoint) 'The named checkpoint was not saved.'
    }

    Invoke-LabCheck -Command 'Get-VirtualMachineReport' -Test {
        $all = @(Get-VirtualMachineReport)
        $vm = $all | Where-Object Name -EQ $blankName
        Assert-Lab ($all.Count -eq 2 -and $all.Name -contains $copyName -and $vm.State -eq 'Off' -and
            $vm.Generation -eq 2 -and $vm.Checkpoints -eq 1 -and $vm.Disks) 'The VM inventory disagrees with the fixtures.'
    }

    Invoke-LabCheck -Command 'Get-VirtualCheckpointReport' -Detail 'Compared checkpoint identity, referenced bytes and age filters against a fresh checkpoint.' -Test {
        $all = @(Get-VirtualCheckpointReport -VMName $blankName)
        $old = @(Get-VirtualCheckpointReport -OlderThanDays 1)
        Assert-Lab ($all.Count -eq 1 -and $all[0].Name -eq $checkpoint -and $all[0].VMName -eq $blankName -and
            $all[0].AgeDays -eq 0 -and $all[0].ReferencedDiskBytes -gt 0 -and -not $all[0].Error) 'Unexpected checkpoint details.'
        Assert-Lab ($old.Count -eq 0) 'The new checkpoint was reported as old.'
    }

    Invoke-LabCheck -Command 'Get-VirtualDiskHealth' -Detail 'Checked the live differencing chain, standalone template, volume capacity and Test-VHD results.' -Test {
        # A saved checkpoint can appear before Get-VMHardDiskDrive publishes the new active path.
        $deadline = [datetime]::UtcNow.AddSeconds(60)
        do {
            $active = (Get-VMHardDiskDrive -VMName $blankName).Path
            if ($active -and $active -ne $blankPath) { break }
            Start-Sleep -Seconds 2
        } while ([datetime]::UtcNow -lt $deadline)
        Assert-Lab ($active -and $active -ne $blankPath) 'Hyper-V did not publish a new active disk within 60 seconds.'
        $native = Get-VHD -Path $active
        Assert-Lab ($native.VhdType -eq 'Differencing' -and $native.ParentPath -eq $blankPath) 'Hyper-V reported an unexpected parent disk.'
        $rows = @(Get-VirtualDiskHealth -ScanPath $folder -ValidateDisk)
        $parent = $rows | Where-Object Path -EQ $blankPath
        $child = $rows | Where-Object Path -EQ $active
        $unused = $rows | Where-Object Path -EQ $template
        Assert-Lab ($parent.Reference -eq 'Referenced') "Unexpected checkpoint parent reference '$($parent.Reference)'."
        Assert-Lab ($child.Reference -eq 'Referenced') "Unexpected active disk reference '$($child.Reference)'."
        Assert-Lab ($child.ParentPath -eq $native.ParentPath -and $child.ChainComplete) "Incomplete disk chain. $($child.Error)"
        Assert-Lab ($child.Validation -eq 'Passed') "Active disk validation returned '$($child.Validation)'. $($child.Error)"
        Assert-Lab ($unused.Reference -eq 'UnreferencedInScope' -and $unused.CapacityBytes -eq 24GB -and
            $unused.HostFreeBytes -gt 0 -and $unused.PotentialGrowthBytes -gt 0 -and $unused.Validation -eq 'Passed') 'The standalone template or its capacity was misreported.'
        Assert-Lab ((Get-FileHash -LiteralPath $template).Hash -eq $originalHash) 'The source VHDX changed during inspection.'
    }

    Invoke-LabCheck -Command 'Get-ServerTriage' -Detail 'Read the VMMS and worker admin logs and local disk capacity on SRV01.' -Test {
        $rows = @(Get-ServerTriage -ServerRole HyperV)
        Assert-Lab ($rows.Check -like '*VMMS*Admin' -and $rows.Check -like '*Worker*Admin' -and
            'C:' -in $rows.Check -and 'Unknown' -notin $rows.Status) 'Hyper-V triage missed a log or could not read local diagnostics.'
    }
}
