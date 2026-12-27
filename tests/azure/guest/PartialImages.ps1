#Requires -Version 7.4
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    $member = Get-CimInstance Win32_ComputerSystem
    if ($member.Domain -ne 'toolbox.test' -or $member.DomainRole -ne 3 -or
        $PSScriptRoot -ne 'C:\Program Files\ToolboxLab') { throw 'Offline image tests require the disposable SRV01 member.' }

    # Evaluation WIMs do not offer a supported offline edition change. Use only the attached lab disk.
    Invoke-LabCheck -Command 'Set-ImageProductKey' -Detail 'Verified DISM edition upgrade and public KMS client key acceptance on an offline copy of Windows 11 Pro. No activation or boot.' -Test {
        $metadata = Invoke-RestMethod -Headers @{ Metadata = 'true' } -Uri 'http://169.254.169.254/metadata/instance/compute?api-version=2021-02-01' -NoProxy
        $data = @($metadata.storageProfile.dataDisks)
        Assert-Lab ($data.Count -eq 1 -and $data[0].name -eq "tbx-$LabId-offline" -and $data[0].lun -eq 0) 'Unexpected data disk metadata.'
        $disks = @(Get-Disk | Where-Object { -not $_.IsBoot -and -not $_.IsSystem -and $_.PartitionStyle -eq 'GPT' })
        Assert-Lab ($disks.Count -eq 1 -and $disks[0].Number -gt 0 -and $disks[0].Location -match 'LUN 0$') 'Expected exactly one GPT data disk at LUN 0.'
        $disk = $disks[0]
        if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
        try {
            $part = @(Get-Partition -DiskNumber $disk.Number | Where-Object { $_.Type -eq 'Basic' -and $_.Size -gt 15GB })
            Assert-Lab ($part.Count -eq 1) 'No unique OS partition.'
            if (-not $part[0].DriveLetter) { $part[0] | Add-PartitionAccessPath -AssignDriveLetter }
            $volume = Get-Partition -DiskNumber $disk.Number -PartitionNumber $part[0].PartitionNumber
            $target = "$($volume.DriveLetter):\"
            Assert-Lab ($volume.DriveLetter -and $volume.DiskNumber -eq $disk.Number -and $target -ne "$env:SystemDrive\" -and
                (Test-Path "$target\Windows\System32")) 'Offline path invalid.'
            Import-DismModule
            $edition = (Get-WindowsEdition -Path $target).Edition
            $targets = @((Get-WindowsEdition -Path $target -Target).Edition)
            Assert-Lab ($edition -eq 'Professional' -and 'Enterprise' -in $targets) "Unsupported image: $edition, $targets"
            $null = Set-WindowsEdition -Path $target -Edition Enterprise
            Assert-Lab ((Get-WindowsEdition -Path $target).Edition -eq 'Enterprise') 'DISM edition change failed.'
            # Public generic Windows 11 Enterprise KMS client setup key. No activation.
            $result = Set-ImageProductKey -MountPath $target -ProductKey 'NPPR9-FWDCX-D2C8J-H872K-2YT43'
            Assert-Lab ($result -like 'The product key was added to the image*' -and
                (Get-WindowsEdition -Path $target).Edition -eq 'Enterprise') 'Offline key not accepted.'
        }
        finally { Set-Disk -Number $disk.Number -IsOffline $true }
    }

    function Test-LabMicrosoftSignature {
        param([string]$Path)
        $signature = Get-AuthenticodeSignature -LiteralPath $Path
        $signature.Status -eq 'Valid' -and $signature.SignerCertificate.Subject -match '(^|, )O=Microsoft Corporation(,|$)'
    }

    function Get-LabMedia {
        param([string]$Uri, [string]$File)
        # The evaluation ISO is over 8 GB. Resume interrupted responses in this run's scratch folder.
        # Always check the media below before using it, even after a successful HTTP response.
        $deadline = [datetime]::UtcNow.AddMinutes(20)
        for ($attempt = 1; $attempt -le 4; $attempt++) {
            $seconds = [int]($deadline - [datetime]::UtcNow).TotalSeconds
            if ($seconds -le 0) { break }
            try {
                $resume = Test-Path -LiteralPath $File -PathType Leaf
                Invoke-WebRequest -Uri $Uri -MaximumRedirection 0 -OutFile $File -Resume:$resume -TimeoutSec $seconds
                return $true
            }
            catch {
                if ($attempt -lt 4) { Start-Sleep -Seconds 10 }
            }
        }
        return $false
    }

    # Keep the original media for the nested VM check. Never expose a partial or unchecked ISO there.
    $iso = Join-Path $PSScriptRoot 'server2025.iso'
    $scratch = (New-Item -ItemType Directory -Path "$PSScriptRoot\media-$([guid]::NewGuid().ToString('N'))").FullName
    $download = "$scratch\evaluation.iso"
    $wim = "$scratch\server.wim"
    $mount = (New-Item -ItemType Directory -Path "$scratch\mount").FullName
    $source = 'https://software-static.download.prss.microsoft.com/dbazure/998969d5-f34g-4e03-ac9d-1f9786c66749/26100.32230.260111-0550.lt_release_svc_refresh_SERVER_EVAL_x64FRE_en-us.iso'
    if ((Get-PSDrive C).Free -lt 40GB -or -not (Get-LabMedia $source $download)) {
        foreach ($command in 'Add-UpdateToImage', 'New-UnattendedSetup') {
            Skip-LabCheck -Command $command -Reason 'Microsoft Server 2025 evaluation ISO unavailable or less than 40 GB free.'
        }
        return
    }
    if ((Get-Item -LiteralPath $download).Length -ne 8152356864) { throw 'Unexpected evaluation media length.' }
    Import-DismModule
    $disc = Mount-DiskImage -ImagePath $download -PassThru
    try {
        $drive = '{0}:\' -f ($disc | Get-Volume).DriveLetter
        if (-not (Test-LabMicrosoftSignature (Join-Path $drive 'setup.exe'))) { throw 'Server media setup signature mismatch.' }
        $sourceImage = Join-Path $drive 'sources\install.wim'
        $image = Get-WindowsImage -ImagePath $sourceImage -Index 1
        if ($image.EditionId -notin 'ServerStandardEval', 'ServerStandardEvalCor' -or ([version]$image.Version).Build -ne 26100 -or
            -not $image.ImageName) { throw 'Unexpected Windows Server evaluation image.' }
        $null = Export-WindowsImage -SourceImagePath $sourceImage -SourceIndex 1 -DestinationImagePath $wim -CheckIntegrity -CompressionType Fast
    }
    finally { $null = Dismount-DiskImage -ImagePath $download }
    [IO.File]::Move($download, $iso)

    $null = Mount-WindowsImage -ImagePath $wim -Index 1 -Path $mount -CheckIntegrity -ReadOnly
    try { $before = @(Get-WindowsPackage -Path $mount | ForEach-Object PackageName) }
    finally { $null = Dismount-WindowsImage -Path $mount -Discard }

    # Microsoft Update Catalog, Server 2025 x64 .NET cumulative update KB5087051.
    $updates = (New-Item -ItemType Directory -Path "$scratch\updates").FullName
    $update = "$updates\KB5087051.msu"
    $url = 'https://catalog.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/3e11ae04-442d-4988-8d96-979aa04e7de6/public/windows11.0-kb5087051-x64-ndp481_1b5e85a299767e6186f9c693037df973254662d9.msu'
    if (Get-LabMedia $url $update) {
        Invoke-LabCheck -Command 'Add-UpdateToImage' -Detail 'Applied KB5087051 to a Server 2025 evaluation WIM and remounted the saved file to verify the new .NET rollup.' -Test {
            Assert-Lab ((Get-FileHash -LiteralPath $update).Hash -eq '7875832B4795065E16D6F6141324C8A50BDC298A41C9B04D4E0B406DC56C83FA') 'Update Catalog package hash mismatch.'
            $result = Add-UpdateToImage -ImagePath $wim -UpdatePath $updates
            Assert-Lab ($result.Image -eq $wim -and $result.AddedUpdates -eq 1) 'The offline update was not added.'
            $null = Mount-WindowsImage -ImagePath $wim -Index 1 -Path $mount -ReadOnly
            try {
                $added = @(Get-WindowsPackage -Path $mount | Where-Object {
                    $_.PackageName -like '*DotNetRollup*' -and $_.PackageName -notin $before -and
                    $_.PackageState -in 'Installed', 'InstallPending'
                })
                Assert-Lab ($added.Count -gt 0) 'No new installed or pending .NET rollup appeared on remount.'
            }
            finally { $null = Dismount-WindowsImage -Path $mount -Discard }
        }
    }
    else { Skip-LabCheck -Command 'Add-UpdateToImage' -Reason 'Microsoft Update Catalog did not serve KB5087051.' }

    # Install only the ADK Deployment Tools. Do not boot the generated answer file.
    $adk = "$scratch\adksetup.exe"
    $adkUrl = 'https://download.microsoft.com/download/8e0c0f5a-abb5-4358-a51b-168eb40b1590/adk/adksetup.exe'
    if (Get-LabMedia $adkUrl $adk) {
        Invoke-LabCheck -Command 'New-UnattendedSetup' -Detail 'Built a Server 2025 evaluation ISO and verified its answer file, installation image and both boot loaders on remount.' -Test {
            Assert-Lab ((Get-FileHash -LiteralPath $adk).Hash -eq 'AC6A930FDB5C2980BA5FEFE606D47EDAAFCF5F647B4337411500D158EA77300F' -and
                (Test-LabMicrosoftSignature $adk)) 'ADK installer signature or hash mismatch.'
            $process = Start-Process -FilePath $adk -ArgumentList '/quiet /norestart /features OptionId.DeploymentTools' -Wait -PassThru
            Assert-Lab ($process.ExitCode -in 0, 3010) "ADK setup returned $($process.ExitCode)."
            $output = "$scratch\output"
            $files = @(New-UnattendedSetup -SourceIso $iso -Edition $image.ImageName -OutputFolder $output)
            $built = @($files.File -like '*.iso')
            Assert-Lab ($built.Count -eq 1 -and $built[0] -ne $iso) 'Expected a separate ISO file.'
            $media = Mount-DiskImage -ImagePath $built[0] -PassThru
            try {
                $root = '{0}:\' -f ($media | Get-Volume).DriveLetter
                foreach ($file in 'Autounattend.xml', 'boot\etfsboot.com', 'efi\microsoft\boot\efisys.bin', 'sources\install.wim') {
                    Assert-Lab ((Get-Item -LiteralPath (Join-Path $root $file)).Length -gt 0) "Missing $file on the generated ISO."
                }
                $answer = Join-Path $root 'Autounattend.xml'
                Assert-Lab ((Get-FileHash -LiteralPath $answer).Hash -eq (Get-FileHash -LiteralPath "$output\Autounattend.xml").Hash) 'The ISO answer file differs from the original.'
                $xml = [xml](Get-Content -LiteralPath $answer -Raw)
                $value = $xml.SelectSingleNode("//*[local-name()='InstallFrom']/*[local-name()='MetaData']/*[local-name()='Value']")
                Assert-Lab ($value.InnerText -eq $image.ImageName) 'The answer file targets the wrong edition.'
            }
            finally { $null = Dismount-DiskImage -ImagePath $built[0] }
        }
    }
    else { Skip-LabCheck -Command 'New-UnattendedSetup' -Reason 'Microsoft ADK Deployment Tools installer unavailable.' }

    # Only delete scratch media once DISM has detached every image. The original ISO stays in the lab folder.
    if (-not (Get-WindowsImage -Mounted | Where-Object ImagePath -EQ $wim)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force
    }
}
