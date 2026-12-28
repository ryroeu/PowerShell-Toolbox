# No Hyper-V commands are loaded. The file fixtures contain plain text, never real VM images.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares setup variables across test blocks.')]
param()

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
    function Get-VM {
        param($ComputerName)
        if ($ComputerName) { $fixture.Hosts.Add($ComputerName) }
        $fixture.Machines
    }
    function Get-VMSnapshot {
        param($VM)
        $VM.Snapshots
    }
    function Get-VMHardDiskDrive {
        param($VM, $VMSnapshot)
        if ($fixture.InventoryFails) { throw 'Cannot read VM drives.' }
        ($VM ?? $VMSnapshot).Drives
    }
    function Get-VHD {
        param($Path, $ComputerName)
        if ($ComputerName) { $fixture.Hosts.Add($ComputerName) }
        if (-not $fixture.Disks.ContainsKey($Path)) { throw "Inaccessible disk $Path." }
        $fixture.Disks[$Path]
    }
    function Get-Volume {
        param($FilePath)
        if ($fixture.NoVolume) { throw "Cannot find volume for $FilePath." }
        [pscustomobject]@{ SizeRemaining = 5GB; Size = 100GB }
    }
    function Test-VHD {
        param($Path)
        $fixture.Tests.Add($Path)
        if ($fixture.TestFails) { throw 'Validation unavailable.' }
        $Path -ne $fixture.Invalid
    }
    function New-VHD {
        param($Path, $SizeBytes, [switch]$Dynamic)
        $fixture.NewDisk = $PSBoundParameters
        [IO.File]::WriteAllText($Path, 'new disk')
    }
    function New-VM {
        param($Name, $VHDPath, $MemoryStartupBytes, $Generation)
        $fixture.NewMachine = $PSBoundParameters
        [pscustomobject]@{ Name = $Name }
    }
    function Set-VM {
        param($VM, $ProcessorCount, [switch]$DynamicMemory, $MemoryMinimumBytes, $MemoryMaximumBytes, $AutomaticCheckpointsEnabled)
        $fixture.Settings = $PSBoundParameters
        if ($fixture.SetupFails) { throw 'Setup failed.' }
    }
    function Set-VMFirmware {
        param($VM, $EnableSecureBoot, $FirstBootDevice)
        $fixture.Firmware = $PSBoundParameters
    }
    function Set-VMKeyProtector {
        param($VM, [switch]$NewLocalKeyProtector)
        if ($VM.Name -ne $fixture.NewMachine.Name) { throw 'Unexpected key protector target.' }
        $fixture.Key = $NewLocalKeyProtector.IsPresent
    }
    function Enable-VMTPM {
        param($VM)
        $fixture.Tpm = $VM.Name
    }
    function Remove-VM {
        param($VM, [switch]$Force)
        if (-not $Force) { throw 'Unexpected interactive removal.' }
        if ($fixture.RemovalFails) { throw 'Deregistration failed.' }
        $fixture.Removed = $VM.Name
    }
    function New-DiskFixture {
        param($Name, $Parent)
        $path = Join-Path $fixture.Folder $Name
        [IO.File]::WriteAllText($path, "source $Name")
        $fixture.Disks[$path] = [pscustomobject]@{
            VhdFormat = 'VHDX'; VhdType = if ($Parent) { 'Differencing' } else { 'Dynamic' }
            ParentPath = $Parent; Size = 40GB; FileSize = 2GB; Attached = $false
        }
        $path
    }
    function New-HyperVFixture {
        @{
            Folder = (New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid()))).FullName
            Machines = @(); Disks = @{}; Tests = [Collections.Generic.List[string]]::new()
            Hosts = [Collections.Generic.List[string]]::new()
        }
    }
}

Describe 'Hyper-V read-only reports' {
    BeforeEach {
        Mock Test-ToolboxAdministrator { $true }
        $fixture = New-HyperVFixture
        $base = New-DiskFixture 'base.vhdx'
        $delta = New-DiskFixture 'child.avhdx' $base
        $old = New-DiskFixture 'old.vhdx'
        $unused = New-DiskFixture 'unused.vhdx'
        $fixture.Machines = @([pscustomobject]@{
            Name = 'VM01'; ComputerName = 'HV01'
            Drives = @([pscustomobject]@{ Path = $delta })
            Snapshots = @(
                [pscustomobject]@{ Name = 'past'; CreationTime = [datetime]::UtcNow.AddDays(-12); Drives = @([pscustomobject]@{ Path = $old }) }
                [pscustomobject]@{ Name = 'now'; CreationTime = [datetime]::UtcNow; ParentSnapshotName = 'past'; Drives = @([pscustomobject]@{ Path = $delta }) }
            )
        })
    }

    It 'filters exact VM names and ages and queries disk metadata on the selected host' {
        $rows = @(Get-VirtualCheckpointReport -VMName VM01 -HyperVHost HV01 -OlderThanDays 10)
        $rows.Count | Should -Be 1
        $rows[0].Name | Should -Be 'past'
        $rows[0].AgeDays | Should -Be 12
        $rows[0].ReferencedDiskBytes | Should -Be 2GB
        $fixture.Hosts | Should -Be @('HV01', 'HV01')
        @(Get-VirtualCheckpointReport -VMName 'VM*').Count | Should -Be 0
        (Get-VirtualCheckpointReport)[1].ParentSnapshotName | Should -Be 'past'
    }

    It 'keeps a checkpoint visible when disk metadata cannot be read' {
        $fixture.Disks.Remove($old)
        $row = Get-VirtualCheckpointReport -OlderThanDays 1
        $row.Name | Should -Be 'past'
        $row.ReferencedDiskBytes | Should -BeNullOrEmpty
        $row.Error | Should -Match 'Inaccessible'
    }

    It 'discovers VM, checkpoint and parent disks without an implicit directory scan or validation' {
        $rows = @(Get-VirtualDiskHealth)
        $rows.Count | Should -Be 3
        $rows.Path | Should -Not -Contain $unused
        $rows.Reference | Sort-Object -Unique | Should -Be 'Referenced'
        ($rows | Where-Object Path -EQ $base).References | Should -Match 'Parent of'
        ($rows | Where-Object Path -EQ $old).References | Should -Match 'Checkpoint'
        $fixture.Tests.Count | Should -Be 0
    }

    It 'deduplicates scans, reports growth and capacity risk and distinguishes failed validation' {
        $fixture.Invalid = $unused
        $fixture.Disks[$old].VhdType = 'Fixed'
        $rows = @(Get-VirtualDiskHealth -ScanPath $fixture.Folder, $unused -ValidateDisk)
        $rows.Count | Should -Be 4
        $fixture.Tests.Count | Should -Be 4
        $file = $rows | Where-Object Path -EQ $unused
        $file.Reference | Should -Be 'UnreferencedInScope'
        $file.Validation | Should -Be 'Failed'
        $file.HostFreePercent | Should -Be 5
        $file.LowFreeSpace | Should -BeTrue
        $file.PotentialGrowthBytes | Should -Be 38GB
        $file.GrowthExceedsFree | Should -BeTrue
        ($rows | Where-Object Path -EQ $old).GrowthExceedsFree | Should -BeFalse
        ($rows | Where-Object Path -EQ $delta).Validation | Should -Be 'Passed'
    }

    It 'tracks parents of unattached files and disks attached outside a VM' {
        $fixture.Disks[$unused].Attached = $true
        $parent = New-DiskFixture 'standalone.vhdx'
        $null = New-DiskFixture 'offline.avhdx' $parent
        $rows = @(Get-VirtualDiskHealth -ScanPath $fixture.Folder)
        ($rows | Where-Object Path -EQ $parent).Reference | Should -Be 'Referenced'
        ($rows | Where-Object Path -EQ $unused).Reference | Should -Be 'Attached'
    }

    It 'keeps a new differencing disk unknown until Hyper-V publishes its drive path' {
        $drive = $fixture.Machines[0].Drives[0]
        $drive.Path = $base
        $fixture.Machines[0].Snapshots[1].Drives[0].Path = $base
        $pending = New-DiskFixture 'pending.vhdx' $base
        $rows = @(Get-VirtualDiskHealth -ScanPath $fixture.Folder -ValidateDisk)
        foreach ($path in $delta, $pending) {
            $row = $rows | Where-Object Path -EQ $path
            $row.Reference | Should -Be 'Unknown'
            $row.ChainComplete | Should -BeTrue
            $row.Validation | Should -Be 'Passed'
            $row.Error | Should -Match 'Recheck'
        }
        ($rows | Where-Object Path -EQ $unused).Reference | Should -Be 'UnreferencedInScope'
        $drive.Path = $delta
        (Get-VirtualDiskHealth | Where-Object Path -EQ $delta).Reference | Should -Be 'Referenced'
    }

    It 'marks unknown references on incomplete metadata and refuses incomplete VM inventory' {
        $fixture.Disks.Remove($base)
        $rows = @(Get-VirtualDiskHealth -ScanPath $fixture.Folder)
        ($rows | Where-Object Path -EQ $delta).ChainComplete | Should -BeFalse
        ($rows | Where-Object Path -EQ $unused).Reference | Should -Be 'Unknown'
        $fixture.InventoryFails = $true
        { Get-VirtualDiskHealth -ScanPath $fixture.Folder } | Should -Throw '*Cannot read VM drives*'
    }

    It 'terminates cyclic chains and preserves unknown capacity and validation' {
        $fixture.Disks[$base].ParentPath = $delta
        $fixture.NoVolume = $fixture.TestFails = $true
        $row = Get-VirtualDiskHealth -ValidateDisk | Where-Object Path -EQ $delta
        $row.ChainComplete | Should -BeFalse
        $row.Error | Should -Match 'Parent loop'
        $row.LowFreeSpace | Should -BeNullOrEmpty
        $row.Validation | Should -Be 'Unknown'
    }
}

Describe 'Hyper-V provisioning' {
    BeforeEach {
        Mock Test-ToolboxAdministrator { $true }
        $fixture = New-HyperVFixture
        $options = @{ VMName = 'guest'; VhdFolder = $fixture.Folder }
        $source = New-DiskFixture 'golden.vhdx'
        $destination = Join-Path $fixture.Folder 'guest.vhdx'
    }

    It 'keeps blank disk defaults and enables Secure Boot' {
        $vm = New-VirtualMachine @options
        $vm.Processors | Should -Be 2
        $fixture.NewDisk.SizeBytes | Should -Be 80GB
        $fixture.NewMachine.Generation | Should -Be 2
        $fixture.NewMachine.MemoryStartupBytes | Should -Be 4GB
        $fixture.Firmware.EnableSecureBoot | Should -Be 'On'
        $vm.Tpm | Should -BeFalse
    }

    It 'applies preset defaults and respects explicit overrides' {
        $null = New-VirtualMachine @options -Role SQLServer -Processors 1
        $fixture.Settings.ProcessorCount | Should -Be 1
        $fixture.NewDisk.SizeBytes | Should -Be 160GB
        $fixture.NewMachine.MemoryStartupBytes | Should -Be 8GB
    }

    It 'copies the template independently and adds the Windows 11 TPM' {
        $vm = New-VirtualMachine @options -Role Windows11 -TemplateVhdPath $source
        $vm.Tpm | Should -BeTrue
        $fixture.Key | Should -BeTrue
        $fixture.Tpm | Should -Be 'guest'
        $fixture.NewMachine.VHDPath | Should -Be $destination
        (Get-FileHash $destination).Hash | Should -Be (Get-FileHash $source).Hash
        [IO.File]::WriteAllText($destination, 'modified')
        [IO.File]::ReadAllText($source) | Should -Be 'source golden.vhdx'
    }

    It 'rejects unsafe and conflicting source options before writing' {
        { New-VirtualMachine @options -TemplateVhdPath $source -DiskSizeGB 80 } | Should -Throw '*cannot be combined*'
        { New-VirtualMachine @options -TemplateVhdPath $source -IsoPath 'test.iso' } | Should -Throw '*cannot be combined*'
        $fixture.Disks[$source].Attached = $true
        { New-VirtualMachine @options -TemplateVhdPath $source } | Should -Throw '*detached*'
        $fixture.Disks[$source].Attached = $false
        $fixture.Disks[$source].VhdType = 'Differencing'
        { New-VirtualMachine @options -TemplateVhdPath $source } | Should -Throw '*standalone*'
        $fixture.Disks[$source].VhdType = 'Dynamic'
        $fixture.Invalid = $source
        { New-VirtualMachine @options -TemplateVhdPath $source } | Should -Throw '*valid*'
        $options.VMName = '..\outside'
        { New-VirtualMachine @options } | Should -Throw '*single VM name*'
        Test-Path -LiteralPath $destination | Should -BeFalse
    }

    It 'never overwrites an existing destination or its own source' {
        $options.VMName = 'golden'
        { New-VirtualMachine @options -TemplateVhdPath $source } | Should -Throw '*already exists*'
        [IO.File]::ReadAllText($source) | Should -Be 'source golden.vhdx'
    }

    It 'removes only the private copy after rollback and retains it on deregistration failure' {
        $fixture.SetupFails = $true
        { New-VirtualMachine @options -TemplateVhdPath $source } | Should -Throw '*Setup failed*'
        $fixture.Removed | Should -Be 'guest'
        Test-Path -LiteralPath $destination | Should -BeFalse
        $fixture.RemovalFails = $true
        { New-VirtualMachine @options -TemplateVhdPath $source } | Should -Throw '*Deregistration failed*'
        Test-Path -LiteralPath $destination | Should -BeTrue
        [IO.File]::ReadAllText($source) | Should -Be 'source golden.vhdx'
    }
}
