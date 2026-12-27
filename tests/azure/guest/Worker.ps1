#Requires -Version 7.4
# One on-demand Task Scheduler invocation under the temporary domain identity.
[CmdletBinding()]
param(
    [ValidatePattern('^ToolboxLab-[a-f0-9]{32}$')][string]$PipeName,
    [ValidateSet('DC01','DC02','SRV01')][string]$Machine,
    [string]$LabId, [string]$SubscriptionId, [string]$Phase
)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or [Security.Principal.WindowsIdentity]::GetCurrent().Name -ne 'TOOLBOX\suiteadmin') {
    throw 'Unexpected worker identity.'
}
$pipe = [IO.Pipes.NamedPipeClientStream]::new('.', $PipeName, 'InOut', 'Asynchronous', 'Identification')
try {
    $pipe.Connect(30000)
    $reader = [IO.StreamReader]::new($pipe)
    $writer = [IO.StreamWriter]::new($pipe, [Text.UTF8Encoding]::new($false))
    $writer.AutoFlush = $true
    $writer.WriteLine('READY')
    $stdin = [Console]::In
    try {
        # The input stream is shared only with the VM agent for this invocation.
        [Console]::SetIn($reader)
        $result = & "$PSScriptRoot\Run.ps1" -Phase $Phase -Machine $Machine -LabId $LabId -SubscriptionId $SubscriptionId
        $packet = @($result | Where-Object { $_ -match '^LABRESULT=[A-Za-z0-9+/=]+$' })
        if ($Phase -eq 'Promote') { $writer.WriteLine('PROMOTED') }
        elseif ($packet.Count -eq 1) { $writer.WriteLine([string]$packet[0]) }
        else { throw 'Worker returned an incomplete report.' }
    }
    catch {
        $message = $_.Exception.Message -replace '\s+', ' '
        $writer.WriteLine("WORKERERROR=$message")
        throw 'Lab worker failed.'
    }
    finally { [Console]::SetIn($stdin) }
}
finally { $pipe.Dispose() }
