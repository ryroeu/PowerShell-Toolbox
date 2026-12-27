#Requires -Version 7.4
# MSIX installation requires a real desktop session before the machine joins the lab domain.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('DesktopPrepare', 'PartialDesktop', 'Worker')][string]$Mode,
    [Parameter(Mandatory)][string]$LabId,
    [Parameter(Mandatory)][string]$SubscriptionId
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = $PSScriptRoot
. "$root\Identity.ps1"
. "$root\Checks.ps1"
$expectedComputer = 'SRV01'
Assert-LabMachine -ComputerName $expectedComputer
$member = Get-CimInstance Win32_ComputerSystem
if ($member.PartOfDomain -or $member.DomainRole -ne 2 -or $root -ne 'C:\Program Files\ToolboxLab' -or
    $PSHOME -ne "$root\pwsh" -or (Get-Content "$root\owner.txt" -Raw) -cne $LabId) {
    throw 'Expected a standalone lab machine before domain join.'
}
$name = "W$LabId"
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$stateFile = "$root\desktop-state.json"
if ($Mode -eq 'Worker') {
    $state = Get-Content $stateFile -Raw | ConvertFrom-Json
    if ($state.Lab -cne $LabId -or $identity.User.Value -ne $state.Sid -or $env:USERNAME -ne $name -or
        (Get-Process -Id $PID).SessionId -eq 0 -or $identity.IsSystem) { throw 'Expected the test desktop user.' }
    . "$root\AdminToolbox.ps1"
    $LabResults = [Collections.Generic.List[object]]::new()
    # App Installer registration is per user.
    $windowsPowerShell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $env:Path += ";$env:LOCALAPPDATA\Microsoft\WindowsApps"
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        $null = & $windowsPowerShell -NoProfile -NonInteractive -Command 'Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe' 2>$null
    }
    function Get-LabInstalledShell {
        $msi = "$env:ProgramFiles\PowerShell\7\pwsh.exe"
        if (Test-Path -LiteralPath $msi) { return $msi }
        $app = & $windowsPowerShell -NoProfile -NonInteractive -Command '(Get-AppxPackage Microsoft.PowerShell).InstallLocation'
        if ($LASTEXITCODE) { throw 'Unable to inspect the installed PowerShell packages.' }
        if ($app -and (Test-Path -LiteralPath "$app\pwsh.exe")) { return "$app\pwsh.exe" }
    }
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        Skip-LabCheck -Command 'Install-LatestPowerShell' -Reason 'App Installer did not register WinGet for the lab user.'
    }
    elseif (Get-LabInstalledShell) {
        Skip-LabCheck -Command 'Install-LatestPowerShell' -Reason 'The member already had packaged PowerShell. A clean installation could not be verified.'
    }
    else {
        Invoke-LabCheck -Command 'Install-LatestPowerShell' -Detail 'Installed packaged PowerShell via WinGet and launched the new executable separately from the portable runner.' -Test {
            # A new user may have App Installer without its local package index (0x8a15000f).
            $null = & winget.exe source update --name winget --disable-interactivity
            $query = 'show', '--id', 'Microsoft.PowerShell', '--exact', '--source', 'winget', '--accept-source-agreements', '--disable-interactivity'
            $null = & winget.exe @query
            if ($LASTEXITCODE -eq -1978335217) {
                $versionText = & winget.exe --version
                $file = if ([version]($versionText.TrimStart('v')) -ge [version]'1.10') { 'source2.msix' } else { 'source.msix' }
                $local = Join-Path $env:TEMP $file
                Invoke-WebRequest -Uri "https://cdn.winget.microsoft.com/cache/$file" -OutFile $local -TimeoutSec 180
                $signature = Get-AuthenticodeSignature -LiteralPath $local
                Assert-Lab ($signature.Status -eq 'Valid' -and $signature.SignerCertificate.Subject -match '(^|, )O=Microsoft Corporation(,|$)') 'Unexpected WinGet index signature.'
                $null = & $windowsPowerShell -NoProfile -NonInteractive -Command "Add-AppxPackage -Path (Join-Path ([IO.Path]::GetTempPath()) '$file') -ErrorAction Stop"
                $null = & winget.exe @query
            }
            Assert-Lab ($LASTEXITCODE -eq 0) "WinGet could not find Microsoft.PowerShell in its index (exit $LASTEXITCODE)."
            $answer = Install-LatestPowerShell
            Assert-Lab ($answer -like 'PowerShell was installed.*') 'WinGet did not report an installation.'
            $installed = Get-LabInstalledShell
            Assert-Lab ($installed -and $installed -ne "$PSHOME\pwsh.exe") 'Packaged PowerShell was not installed.'
            $installedVersion = & $installed -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()'
            Assert-Lab ($LASTEXITCODE -eq 0 -and [version]$installedVersion -ge [version]'7.4') 'The new PowerShell failed its version check.'
        }
    }
    $LabResults | ConvertTo-Json -Compress | Set-Content "$env:USERPROFILE\desktop-package.json"
    return
}

Assert-LabGuest -ComputerName $expectedComputer
if (-not $identity.IsSystem) { throw 'Expected the Azure VM agent.' }
$logon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
function Restore-LabSignIn {
    param([System.Collections.IDictionary]$Previous)
    Set-ItemProperty $logon -Name AutoAdminLogon -Value '0'
    foreach ($property in 'DefaultPassword', 'AutoLogonCount', 'DefaultUserName', 'DefaultDomainName', 'AutoAdminLogon') {
        if ($Previous.ContainsKey($property)) {
            Set-ItemProperty $logon -Name $property -Value $Previous[$property]
        }
        elseif ($property -in (Get-Item $logon).GetValueNames()) {
            Remove-ItemProperty -LiteralPath $logon -Name $property
        }
    }
    if ('DefaultPassword' -in (Get-Item $logon).GetValueNames() -or (Get-ItemProperty $logon).AutoAdminLogon -eq '1') { throw 'Failed to clear temporary sign-in.' }
}

if ($Mode -eq 'DesktopPrepare') {
    if ($member.UserName) { throw 'Unexpected desktop session.' }
    $key = Get-Item $logon
    if ($key.GetValue('AutoAdminLogon') -eq '1' -or 'DefaultPassword' -in $key.GetValueNames() -or
        'AutoLogonCount' -in $key.GetValueNames() -or (Test-Path $stateFile) -or (Get-LocalUser -Name $name -ErrorAction SilentlyContinue) -or
        (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) { throw 'An existing sign-in configuration or test user is present.' }
    # One temporary local desktop login on the disposable standalone VM, in the Users group only.
    $pw = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(26)) + 'u7!'
    $secure = [securestring]::new()
    foreach ($ch in $pw.ToCharArray()) { $secure.AppendChar($ch) }
    try {
        $user = New-LocalUser -Name $name -Password $secure -AccountExpires (Get-Date).AddMinutes(30)
        if ($user.SID.Value -notin (Get-LocalGroupMember -SID S-1-5-32-545).SID.Value) { Add-LocalGroupMember -SID S-1-5-32-545 -Member $user }
        if ($user.SID.Value -in (Get-LocalGroupMember -SID S-1-5-32-544).SID.Value) { throw 'Expected a standard account.' }
        $saved = @{ Sid = $user.SID.Value; Lab = $LabId; Previous = @{} }
        foreach ($property in 'AutoAdminLogon', 'DefaultUserName', 'DefaultDomainName') {
            if ($property -in $key.GetValueNames()) { $saved.Previous[$property] = $key.GetValue($property) }
        }
        $saved | ConvertTo-Json -Compress | Set-Content $stateFile
        $null = New-ItemProperty $logon -Name AutoLogonCount -Value 1 -PropertyType DWord
        $null = New-ItemProperty $logon -Name DefaultPassword -Value $pw -PropertyType String
        Set-ItemProperty $logon -Name DefaultUserName -Value $name
        Set-ItemProperty $logon -Name DefaultDomainName -Value $env:COMPUTERNAME
        Set-ItemProperty $logon -Name AutoAdminLogon -Value '1'
        return
    }
    catch {
        if ($saved) { Restore-LabSignIn -Previous $saved.Previous }
        if ($user) { Remove-LocalUser -SID $user.SID }
        throw 'Temporary desktop account setup failed.'
    }
    finally { $secure.Dispose(); $pw = $null }
}

$state = Get-Content $stateFile -Raw | ConvertFrom-Json -AsHashtable
if ($state.Lab -cne $LabId -or $state.Sid -ne (Get-LocalUser -Name $name).SID.Value -or
    $state.Sid -in (Get-LocalGroupMember -SID S-1-5-32-544).SID.Value) { throw 'Expected a temporary, non-admin user.' }
try {
    $limit = (Get-Date).AddMinutes(3)
    while ((Get-CimInstance Win32_ComputerSystem).UserName -ne "$env:COMPUTERNAME\$name" -and (Get-Date) -lt $limit) { Start-Sleep -Seconds 5 }
    Restore-LabSignIn -Previous $state.Previous
    if ((Get-CimInstance Win32_ComputerSystem).UserName -ne "$env:COMPUTERNAME\$name") { throw 'No test desktop session.' }
    $userProfile = Get-CimInstance Win32_UserProfile -Filter "SID='$($state.Sid)'"
    if (-not $userProfile.Loaded) { throw 'Expected a loaded profile.' }
    $answer = Join-Path $userProfile.LocalPath 'desktop-package.json'
    if (Test-Path $answer) { throw 'Already attempted.' }
    $arguments = '-NoLogo -NoProfile -File "{0}" -Mode Worker -LabId {1} -SubscriptionId {2}' -f $PSCommandPath, $LabId, $SubscriptionId
    $action = New-ScheduledTaskAction -Execute "$PSHOME\pwsh.exe" -Argument $arguments -WorkingDirectory $root
    $principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$name" -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    $null = Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings
    try {
        Start-ScheduledTask -TaskName $name
        $deadline = (Get-Date).AddMinutes(11)
        do {
            Start-Sleep -Seconds 10
            if ((Get-ScheduledTask -TaskName $name).State -ne 'Running') { break }
        } until((Get-Date) -gt $deadline)
        if (-not (Test-Path $answer)) { throw "No desktop result. Task exit $((Get-ScheduledTaskInfo -TaskName $name).LastTaskResult)." }
        $row = Get-Content $answer -Raw | ConvertFrom-Json
        if ($row.Command -ne 'Install-LatestPowerShell' -or $row.Status -notin 'Passed', 'Failed', 'Skipped') { throw 'Invalid result.' }
        if ($row.Status -eq 'Passed') {
            $package = Get-AppxPackage -User $state.Sid -Name Microsoft.PowerShell
            if (-not $package -or $package.PublisherId -ne '8wekyb3d8bbwe' -or $package.Status -ne 'Ok') { throw 'Missing installed Microsoft PowerShell package.' }
            $row.Detail = "Installed Microsoft.PowerShell $($package.Version) via WinGet in a standard local desktop session, launched pwsh, and confirmed MSIX registration."
        }
        $packet = ConvertTo-LabPacket @{ LabId = $LabId; Machine = $expectedComputer; Suite = $Mode; Results = @($row); Error = '' }
    }
    finally {
        if ((Get-ScheduledTask -TaskName $name).State -eq 'Running') { Stop-ScheduledTask -TaskName $name }
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
    }
}
finally {
    Restore-LabSignIn -Previous $state.Previous
    $desktopShell = Get-Process -Name explorer -IncludeUserName -ErrorAction SilentlyContinue | Where-Object UserName -EQ "$env:COMPUTERNAME\$name"
    if ($desktopShell -and $desktopShell.SessionId -gt 0) { logoff.exe $desktopShell.SessionId }
    Remove-LocalUser -SID $state.Sid
    if ((Get-LocalUser -Name $name -ErrorAction SilentlyContinue) -or 'DefaultPassword' -in (Get-Item $logon).GetValueNames() -or
        (Get-ItemProperty $logon).AutoAdminLogon -eq '1' -or (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) { throw 'Cleanup incomplete.' }
}
"LABRESULT=$packet"
