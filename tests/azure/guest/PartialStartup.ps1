#Requires -Version 7.4
# Only the disconnected nested VM enters recovery. Never request Advanced startup on an Azure VM.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    $member = Get-CimInstance Win32_ComputerSystem
    if ($member.Domain -ne 'toolbox.test' -or $member.DomainRole -ne 3 -or
        $PSScriptRoot -ne 'C:\Program Files\ToolboxLab' -or @(Get-VM).Count) { throw 'Expected an empty, disposable Hyper-V member.' }
    $iso = "$PSScriptRoot\server2025.iso"
    if (-not (Test-Path -LiteralPath $iso)) {
        Skip-LabCheck -Command 'Restart-ToStartupOption' -Reason 'The checked Server 2025 ISO was unavailable for a bootable guest.'
        return
    }

    Invoke-LabCheck -Command 'Restart-ToStartupOption' -Detail 'Ran interactively inside an isolated Hyper-V guest, read the recovery menu from its console, selected Continue and verified a later Windows boot.' -Test {
        $name = "Recovery-$LabId"
        $folder = (New-Item -ItemType Directory -Path "$PSScriptRoot\$name-$([guid]::NewGuid().ToString('N'))").FullName
        $vhd = "$folder\blank.vhdx"
        $password = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(24)) + 'z5!'
        $secret = [securestring]::new()
        foreach ($letter in $password.ToCharArray()) { $secret.AppendChar($letter) }
        $credential = [pscredential]::new('Administrator',$secret)
        # Apply the Microsoft evaluation WIM to a newly created VHDX. Never use a fixed host disk number.
        $null = New-VHD -Path $vhd -Dynamic -SizeBytes 48GB
        $disk = Mount-VHD -Path $vhd -PassThru | Get-Disk
        try {
            Assert-Lab ($disk.Number -gt 0 -and "$($disk.BusType)" -in 'File Backed Virtual','FileBackedVirtual','15' -and
                -not $disk.IsBoot -and -not $disk.IsSystem -and $disk.PartitionStyle -eq 'RAW' -and
                $disk.Size -eq 48GB -and (Get-VHD -Path $vhd).DiskNumber -eq $disk.Number) 'Not the newly created virtual disk.'
            $null = Initialize-Disk -Number $disk.Number -PartitionStyle GPT
            $efi = New-Partition -DiskNumber $disk.Number -Size 260MB -AssignDriveLetter -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
            $null = Format-Volume -Partition $efi -FileSystem FAT32 -Confirm:$false
            $os = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
            $null = Format-Volume -Partition $os -FileSystem NTFS -Confirm:$false
            $root = "$($os.DriveLetter):"
            Assert-Lab ($os.DriveLetter -and $efi.DriveLetter -and $root -ne $env:SystemDrive) 'Invalid guest volumes.'
            $disc = Mount-DiskImage -ImagePath $iso -PassThru
            try {
                $wim = "$(($disc | Get-Volume).DriveLetter):\sources\install.wim"
                Import-DismModule
                $image = Get-WindowsImage -ImagePath $wim -Index 2
                Assert-Lab ($image.EditionId -eq 'ServerStandardEval' -and $image.ImageName -match 'Desktop Experience') 'Expected Server 2025 evaluation desktop.'
                $null = Expand-WindowsImage -ImagePath $wim -Index 2 -ApplyPath "$root\" -CheckIntegrity
            }
            finally { $null = Dismount-DiskImage -ImagePath $iso }
            $null = & bcdboot.exe "$root\Windows" /s "$($efi.DriveLetter):" /f UEFI
            Assert-Lab ($LASTEXITCODE -eq 0) 'Could not initialize the nested boot partition.'
            $null = New-Item -ItemType Directory -Path "$root\Windows\Panther" -Force
            Copy-Item "$PSScriptRoot\pwsh" -Destination "$root\pwsh" -Recurse
            Copy-Item "$PSScriptRoot\AdminToolbox.ps1" -Destination "$root\AdminToolbox.ps1"
            # One-time desktop logon on a guest with no adapter, no lab domain credentials and no Azure agent.
            @"
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
 <settings pass="specialize">
  <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
   <ComputerName>TBXRECOVERY</ComputerName><TimeZone>UTC</TimeZone>
  </component>
 </settings>
 <settings pass="oobeSystem">
  <component name="Microsoft-Windows-International-Core" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
   <InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
  </component>
  <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
   <OOBE><HideEULAPage>true</HideEULAPage><ProtectYourPC>3</ProtectYourPC></OOBE>
   <UserAccounts><AdministratorPassword><Value>$password</Value><PlainText>true</PlainText></AdministratorPassword></UserAccounts>
   <AutoLogon><Password><Value>$password</Value><PlainText>true</PlainText></Password><Enabled>true</Enabled><LogonCount>1</LogonCount><Username>Administrator</Username></AutoLogon>
   <FirstLogonCommands><SynchronousCommand wcm:action="add"><Order>1</Order><CommandLine>C:\pwsh\pwsh.exe -NoProfile -File C:\BootTest.ps1</CommandLine></SynchronousCommand></FirstLogonCommands>
  </component>
 </settings>
</unattend>
"@ | Set-Content -LiteralPath "$root\Windows\Panther\Unattend.xml" -Encoding utf8
            @'
$ErrorActionPreference = 'Stop'
if ($env:COMPUTERNAME -ne 'TBXRECOVERY' -or (Get-Process -Id $PID).SessionId -eq 0 -or
    (Get-CimInstance Win32_ComputerSystem).PartOfDomain -or (Test-Path C:\requested.txt)) { throw 'Unexpected desktop.' }
. C:\AdminToolbox.ps1
$null = & reagentc.exe /enable
if ((& reagentc.exe /info | Out-String) -notmatch 'Windows RE status:\s+Enabled') { throw 'WinRE is not enabled.' }
$start = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks
$response = Restart-ToStartupOption -DelaySeconds 15
if ($response -notlike 'This computer restarts*') { throw 'Missing startup request.' }
$start | Set-Content C:\requested.txt
'@ | Set-Content -LiteralPath "$root\BootTest.ps1"
        }
        finally { Dismount-VHD -Path $vhd }

        $vm = New-VM -Name $name -Generation 2 -VHDPath $vhd -MemoryStartupBytes 3GB -Path $folder
        try {
            Get-VMNetworkAdapter -VM $vm | Remove-VMNetworkAdapter
            Set-VM -VM $vm -ProcessorCount 2 -AutomaticCheckpointsEnabled $false
            Assert-Lab (@(Get-VMNetworkAdapter -VM $vm).Count -eq 0 -and (Get-VMHardDiskDrive -VM $vm).Path -eq $vhd) 'Guest must have only the new disk and no network.'
            Start-VM -VM $vm
            # Windows PowerShell provides the WinRT projection used for built-in English OCR.
            $reader = "$folder\Console.ps1"
            @'
param([guid]$Id)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.SoftwareBitmap,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
$null = [Windows.Globalization.Language,Windows.Globalization,ContentType=WindowsRuntime]
$ocr = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('en-US'))
if (-not $ocr) { throw 'No English OCR engine.' }
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq ('IAsyncOperation' + [char]96 + '1')
} | Select-Object -First 1
$ns = 'root\virtualization\v2'
$system = Get-CimInstance -Namespace $ns -ClassName Msvm_ComputerSystem -Filter "Name='$Id'"
$settings = Get-CimAssociatedInstance -InputObject $system -Association Msvm_SettingsDefineState -ResultClassName Msvm_VirtualSystemSettingData
$service = Get-CimInstance -Namespace $ns -ClassName Msvm_VirtualSystemManagementService
$thumbnail = Invoke-CimMethod -InputObject $service -MethodName GetVirtualSystemThumbnailImage -Arguments @{
    TargetSystem = $settings; WidthPixels = [uint16]800; HeightPixels = [uint16]600
}
# The console can be unavailable briefly while Windows restarts.
if ($thumbnail.ReturnValue -in 32775,32777) { return }
if ($thumbnail.ReturnValue -ne 0) { throw "Guest console returned $($thumbnail.ReturnValue)." }
$pixels = $thumbnail.ImageData
$size = 800 * 600 * 2
# Server 2025 can prepend a four-byte network-order length, including the header itself.
if ($pixels.Length -eq $size + 4 -and
    [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($pixels,0)) -eq $pixels.Length) {
    $frame = New-Object byte[] $size
    [Array]::Copy($pixels,4,$frame,0,$size)
    $pixels = $frame
}
if ($pixels.Length -ne $size) { throw "Unexpected guest console length $($pixels.Length)." }
Add-Type -TypeDefinition @"
public static class ConsolePixels {
    public static byte[] Decode(byte[] rgb) {
        byte[] output = new byte[rgb.Length * 2];
        for (int i = 0; i < rgb.Length; i += 2) {
            int value = rgb[i] + (rgb[i+1] << 8);
            output[2*i] = (byte)((value & 31) * 255 / 31);
            output[2*i+1] = (byte)(((value >> 5) & 63) * 255 / 63);
            output[2*i+2] = (byte)((value >> 11) * 255 / 31);
            output[2*i+3] = 255;
        }
        return output;
    }
}
"@
$buffer = [System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions]::AsBuffer([ConsolePixels]::Decode($pixels))
$bitmap = [Windows.Graphics.Imaging.SoftwareBitmap]::CreateCopyFromBuffer($buffer,'Bgra8',800,600,'Ignore')
$result = $asTask.MakeGenericMethod([Windows.Media.Ocr.OcrResult]).Invoke($null,@($ocr.RecognizeAsync($bitmap))).GetAwaiter().GetResult()
if ($result.Text -match 'Choose an option' -and $result.Text -match 'Continue' -and $result.Text -match 'Trouble\s*shoot') { 'RECOVERY' }
'@ | Set-Content -LiteralPath $reader
            $deadline = [datetime]::UtcNow.AddMinutes(27)
            do {
                Start-Sleep -Seconds 30
                $screen = & powershell.exe -NoProfile -NonInteractive -File $reader -Id $vm.Id 2>&1
                if ($LASTEXITCODE) { throw "Failed to inspect the nested console. $($screen | Select-Object -First 1)" }
            } until ($screen -eq 'RECOVERY' -or [datetime]::UtcNow -gt $deadline)
            Assert-Lab ($screen -eq 'RECOVERY') 'Advanced startup was not observed on the guest console.'
            $system = Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName Msvm_ComputerSystem -Filter "Name='$($vm.Id)'"
            $keyboard = Get-CimAssociatedInstance -InputObject $system -ResultClassName Msvm_Keyboard
            $enter = Invoke-CimMethod -InputObject $keyboard -MethodName TypeKey -Arguments @{ keyCode = [uint32]13 }
            Assert-Lab ($enter.ReturnValue -eq 0) 'Failed to select Continue.'
            $deadline = [datetime]::UtcNow.AddMinutes(5)
            do {
                Start-Sleep -Seconds 15
                try {
                    $verified = Invoke-Command -VMName $name -Credential $credential -ScriptBlock {
                        $before = [long](Get-Content C:\requested.txt -ErrorAction Stop)
                        $env:COMPUTERNAME -eq 'TBXRECOVERY' -and $before -gt 0 -and
                            (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks -gt $before
                    }
                }
                catch { $verified = $false }
            } until ($verified -or [datetime]::UtcNow -gt $deadline)
            Assert-Lab ($verified -eq $true) 'Could not verify the request and subsequent Windows boot.'
        }
        finally {
            $secret.Dispose()
            if ((Get-VM -Id $vm.Id).State -ne 'Off') { Stop-VM -VM $vm -TurnOff -Force }
            Remove-VM -VM $vm -Force
            Remove-Item -LiteralPath $folder -Recurse -Force
        }
    }
}
