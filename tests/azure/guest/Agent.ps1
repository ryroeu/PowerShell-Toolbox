# Executed by the managed command extension under Windows PowerShell.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The VM agent supplies protected parameters as strings. Convert on receipt.')]
[CmdletBinding()]
param($Admin, $Recovery)

$ErrorActionPreference = 'Stop'
# Managed Run Command truncates output. Preserve a redacted error message before teardown.
trap {
    $message = $_.Exception.Message
    foreach ($secret in $Admin, $Recovery) {
        if ($secret) { $message = $message.Replace($secret, '[redacted]') }
    }
    $message = $message -replace '\s+', ' '
    Write-Output "LABERROR=$message"
    # RunAs replaces nonzero exits with a generic Win32 error. Omit the required LABOK marker.
    exit 0
}
$root = 'C:\Program Files\ToolboxLab'
$phase = '__PHASE__'
$machine = '__VM__'
$LabId = '__ID__'
$SubscriptionId = '__SUB__'
. "$root\Identity.ps1"
Assert-LabGuest -ComputerName $machine
if ($phase -in 'Prepare', 'PrepareEndpoint', 'Forest', 'Account', 'Ready', 'Peers', 'InstallHyperV', 'HyperVReady',
    'BeginSchema', 'EndSchema', 'AgingReady') {
    $credential = $null
    if ($Admin -or $Recovery) {
        $value = if ($Admin) { $Admin } else { $Recovery }
        $credential = [pscredential]::new('TOOLBOX\suiteadmin', (ConvertTo-SecureString $value -AsPlainText -Force))
    }
    $null = & "$root\Bootstrap.ps1" -Phase $phase -LabId $LabId -SubscriptionId $SubscriptionId -Machine $machine -Credential $credential
    if ($phase -eq 'AgingReady') {
        # SYSVOL and AD can be ready before DNS has loaded the domain-integrated zone.
        $seed = Get-Content -LiteralPath "$root\age-$LabId.json" -Raw | ConvertFrom-Json
        $server = "$machine.toolbox.test"
        $deadline = [datetime]::UtcNow.AddMinutes(5)
        do {
            try {
                $records = @(Get-DnsServerResourceRecord -ComputerName $server -ZoneName "age-$LabId.test" -RRType A -ErrorAction Stop)
                if ($records.Count) { break }
            }
            catch { Write-Verbose 'Waiting for the lab DNS zone.' }
            Start-Sleep -Seconds 10
        } while ([datetime]::UtcNow -lt $deadline)
        if ($seed.LabId -cne $LabId -or $records.Count -ne 1 -or $records[0].HostName -ne 'old' -or
            -not $records[0].Timestamp -or $records[0].Timestamp.ToUniversalTime().Ticks -ne $seed.Registered) {
            throw 'The original DNS record is unavailable or the test zone has changed.'
        }
    }
}
elseif ($phase -in 'DesktopPrepare','PartialDesktop') {
    if ($machine -ne 'SRV01' -or $Admin -or $Recovery) { throw 'Unexpected desktop test parameters.' }
    $output = & "$root\pwsh\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$root\PartialDesktop.ps1" -Mode $phase -LabId $LabId -SubscriptionId $SubscriptionId
    if ($LASTEXITCODE -ne 0) { throw 'Desktop test setup or cleanup failed.' }
    $output | Where-Object { $_ -match '^LABRESULT=[A-Za-z0-9+/=]+$' }
}
elseif ($phase -in 'Join','PartialUpdate','PartialAging') {
    $inputJson = @{ admin = $Admin; recovery = $Recovery } | ConvertTo-Json -Compress
    $output = $inputJson | & "$root\pwsh\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$root\Run.ps1" -Phase $phase -LabId $LabId -SubscriptionId $SubscriptionId -Machine $machine
    if ($LASTEXITCODE -ne 0) { throw 'Guest runner failed.' }
    $output | Where-Object { $_ -match '^LABRESULT=[A-Za-z0-9+/=]+$' }
}
else {
    # The VM extension cannot reliably start a domain user on a freshly joined Server 2025 VM.
    # Run an on-demand task with no trigger and exchange inputs over a single-use, ACL-bound pipe.
    $account = 'TOOLBOX\suiteadmin'
    $system = Get-CimInstance Win32_ComputerSystem
    if ($system.Domain -ne 'toolbox.test' -or -not $Admin) { throw 'Missing domain membership or protected input.' }
    $name = 'ToolboxLab-' + [guid]::NewGuid().ToString('N')
    $acl = [IO.Pipes.PipeSecurity]::new()
    $acl.AddAccessRule([IO.Pipes.PipeAccessRule]::new($account, 'ReadWrite', 'Allow'))
    $acl.AddAccessRule([IO.Pipes.PipeAccessRule]::new('NT AUTHORITY\SYSTEM', 'FullControl', 'Allow'))
    $pipe = [IO.Pipes.NamedPipeServerStream]::new($name, 'InOut', 1, 'Byte', 'Asynchronous', 4096, 4096, $acl)
    $registered = $false
    try {
        $argsText = '-NoLogo -NoProfile -NonInteractive -File "{0}\Worker.ps1" -PipeName {1} -LabId {2} -SubscriptionId {3} -Machine {4} -Phase {5}' -f $root, $name, $LabId, $SubscriptionId, $machine, $phase
        $action = New-ScheduledTaskAction -Execute "$root\pwsh\pwsh.exe" -Argument $argsText -WorkingDirectory $root
        $minutes = if ($phase -in 'PartialImages','PartialStartup','PartialSetup') { 60 } else { 20 }
        $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes ($minutes + 3))
        $null = Register-ScheduledTask -TaskName $name -Action $action -User $account -Password $Admin -Settings $settings -RunLevel Highest -ErrorAction Stop
        $registered = $true
        $connection = $pipe.WaitForConnectionAsync()
        Start-ScheduledTask -TaskName $name -ErrorAction Stop
        if (-not $connection.Wait(120000)) {
            $code = (Get-ScheduledTaskInfo -TaskName $name).LastTaskResult
            throw "Worker startup timed out (Task Scheduler status $code)."
        }
        # Windows associates the pipe's client token with the last message it read.
        $reader = [IO.StreamReader]::new($pipe)
        $handshake = $reader.ReadLineAsync()
        if (-not $handshake.Wait(15000) -or $handshake.Result -ne 'READY') { throw 'Missing worker handshake.' }
        $connected = $pipe.GetImpersonationUserName()
        $callerSid = [Security.Principal.NTAccount]::new($connected).Translate([Security.Principal.SecurityIdentifier])
        $expectedSid = [Security.Principal.NTAccount]::new($account).Translate([Security.Principal.SecurityIdentifier])
        if ($callerSid.Value -ne $expectedSid.Value) { throw 'Unexpected local pipe identity.' }
        $writer = [IO.StreamWriter]::new($pipe, [Text.UTF8Encoding]::new($false))
        $writer.WriteLine((@{ admin = $Admin; recovery = $Recovery } | ConvertTo-Json -Compress))
        $writer.Flush()
        $read = $reader.ReadLineAsync()
        if (-not $read.Wait($minutes * 60000)) { throw 'Lab worker timed out.' }
        $reply = $read.Result
        if ($reply -match '^WORKERERROR=(.*)') { throw $Matches[1] }
        if ($phase -eq 'Promote' -and $reply -eq 'PROMOTED') { Write-Verbose 'DC02 is ready to restart.' }
        elseif ($reply -match '^LABRESULT=[A-Za-z0-9+/=]+$') { $reply }
        else { throw 'Worker returned no result.' }
    }
    finally {
        $pipe.Dispose()
        if ($registered) {
            if ((Get-ScheduledTask -TaskName $name).State -eq 'Running') { Stop-ScheduledTask -TaskName $name }
            Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction Stop
        }
    }
}
'LABOK'
