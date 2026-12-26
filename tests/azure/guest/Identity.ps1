# Used by both the Windows PowerShell VM agent and the PowerShell 7 suite.
function Assert-LabMachine {
    param([string]$ComputerName, [string]$Id = $LabId, [string]$Subscription = $SubscriptionId)
    if ($env:OS -ne 'Windows_NT' -or $ComputerName -notin 'DC01', 'DC02', 'SRV01' -or
        $env:COMPUTERNAME -ne $ComputerName -or $Id -cnotmatch '^[0-9a-f]{12}$' -or
        $Subscription -notmatch '^[0-9a-f-]{36}$') { throw 'Invalid lab identity.' }
    $client = [Net.WebClient]::new()
    try {
        $client.Proxy = $null
        $client.Headers.Add('Metadata', 'true')
        $uri = 'http://169.254.169.254/metadata/instance/compute?api-version=2021-02-01'
        $metadata = $client.DownloadString($uri) | ConvertFrom-Json -ErrorAction Stop
    }
    finally { $client.Dispose() }

    $tag = @($metadata.tagsList | Where-Object name -EQ 'toolboxLabId')
    if ($metadata.name -ne "tbx-$Id-$ComputerName" -or $metadata.subscriptionId -ne $Subscription -or
        $metadata.resourceGroupName -ne 'ryroeu' -or $tag.Count -ne 1 -or $tag[0].value -cne $Id) {
        throw 'Azure metadata does not match the disposable lab.'
    }
}

function Assert-LabGuest {
    param([string]$ComputerName, [string]$Id = $LabId, [string]$Subscription = $SubscriptionId)
    Assert-LabMachine -ComputerName $ComputerName -Id $Id -Subscription $Subscription
    $marker = Get-Content -LiteralPath 'C:\Program Files\ToolboxLab\owner.txt' -Raw -ErrorAction Stop
    if ($marker -cne $Id) { throw 'Lab marker mismatch.' }
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'The guest command requires an elevated token.'
    }
}
