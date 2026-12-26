# Executed by the managed command extension under Windows PowerShell.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The VM agent supplies protected parameters as strings. Convert on receipt.')]
[CmdletBinding()]
param($Admin, $Recovery)

$ErrorActionPreference = 'Stop'
$root = 'C:\Program Files\ToolboxLab'
$phase = '__PHASE__'
$machine = '__VM__'
$LabId = '__ID__'
$SubscriptionId = '__SUB__'
. "$root\Identity.ps1"
Assert-LabGuest -ComputerName $machine
if ($phase -in 'Prepare', 'Forest', 'Account', 'Ready', 'Peers') {
    $credential = $null
    if ($Admin -or $Recovery) {
        $value = if ($Admin) { $Admin } else { $Recovery }
        $credential = [pscredential]::new('TOOLBOX\suiteadmin', (ConvertTo-SecureString $value -AsPlainText -Force))
    }
    $null = & "$root\Bootstrap.ps1" -Phase $phase -LabId $LabId -SubscriptionId $SubscriptionId -Machine $machine -Credential $credential
}
else {
    $inputJson = @{ admin = $Admin; recovery = $Recovery } | ConvertTo-Json -Compress
    $output = $inputJson | & "$root\pwsh\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$root\Run.ps1" -Phase $phase -LabId $LabId -SubscriptionId $SubscriptionId -Machine $machine
    if ($LASTEXITCODE -ne 0) { throw 'Guest runner failed.' }
    $output | Where-Object { $_ -match '^LABRESULT=[A-Za-z0-9+/=]+$' }
}
'LABOK'
