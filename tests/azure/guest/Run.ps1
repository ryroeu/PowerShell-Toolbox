#Requires -Version 7.4
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Protected inputs arrive over the agent child process stdin pipe.')]
[CmdletBinding()]
param(
    [ValidateSet('Join', 'Promote', 'Directory', 'Controllers', 'Member', 'Network', 'Certificates', 'Audits',
        'DirectoryReports', 'DirectoryExtensions', 'HyperV',
        'PartialMember', 'PartialDirectory', 'PartialVpn', 'PartialImages', 'PartialStartup', 'PartialSetup',
        'PartialUpdate', 'PartialMaintenance', 'SeedAging', 'PartialAging',
        'ADSnippets', 'AuditSnippets', 'NetworkSnippets', 'MemberSnippets', 'ServerSnippets')]
    [string]$Phase,
    [string]$LabId, [string]$SubscriptionId, [string]$Machine
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = $WarningPreference = $InformationPreference = 'SilentlyContinue'
. "$PSScriptRoot\Identity.ps1"
Assert-LabGuest -ComputerName $Machine -Id $LabId -Subscription $SubscriptionId
$DomainName = 'toolbox.test'
$system = Get-CimInstance Win32_ComputerSystem
# The VM agent sends protected inputs via the parent process. Don't pass them to child commands.
$secrets = [Console]::ReadLine() | ConvertFrom-Json
$LabCredential = $null
$agentSuite = $Phase -in 'PartialUpdate','PartialAging'
if ($agentSuite -and ($secrets.admin -or $secrets.recovery)) { throw 'Unexpected agent credentials.' }
if (-not $agentSuite) {
    $LabCredential = [pscredential]::new('TOOLBOX\suiteadmin', (ConvertTo-SecureString $secrets.admin -AsPlainText -Force))
}
if ($Phase -eq 'Promote') { $recovery = ConvertTo-SecureString $secrets.recovery -AsPlainText -Force }
$secrets = $null
if (-not $Phase.EndsWith('Snippets')) { . "$PSScriptRoot\AdminToolbox.ps1" }

if ($Phase -eq 'Join') {
    if ($Machine -notin 'DC02', 'SRV01' -or $system.PartOfDomain -or $system.DomainRole -ne 2) { throw 'Refusing domain join.' }
    $addresses = @(Resolve-DnsName -Name "DC01.$DomainName" -DnsOnly -Type A | Where-Object Type -EQ A)
    if ($addresses.Count -ne 1 -or $addresses[0].IPAddress -ne '10.77.0.4') { throw 'Unexpected first DC.' }
    $join = Join-ComputerToDomain -DomainName $DomainName -Credential $LabCredential -DomainController "DC01.$DomainName"
    if (-not $join.Succeeded -or -not $join.RestartNeeded) { throw 'Join did not report success.' }
    return
}

if ($agentSuite) {
    # BITS needs a logged-on identity. The lab admin expires before the aging suite.
    $valid = if ($Phase -eq 'PartialAging') { $Machine -eq 'DC01' -and $system.DomainRole -eq 5 }
        else { $Machine -eq 'SRV01' -and $system.DomainRole -eq 3 }
    if (-not $valid -or $system.Domain -ne $DomainName -or
        -not [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) { throw 'Unexpected agent worker.' }
}
elseif ($system.Domain -ne $DomainName -or [Security.Principal.WindowsIdentity]::GetCurrent().Name -ne $LabCredential.UserName) {
    throw 'Unexpected lab domain or test identity.'
}
if ($Phase -eq 'Promote') {
    if ($Machine -ne 'DC02' -or $system.DomainRole -ne 3) { throw 'Refusing DC promotion.' }
    $null = Install-DomainController -DomainName $DomainName -Credential $LabCredential -RecoveryPassword $recovery -NoRestart
    return
}

. "$PSScriptRoot\Checks.ps1"
$LabResults = [Collections.Generic.List[object]]::new()
$report = @{ LabId = $LabId; Machine = $Machine; Suite = $Phase; Results = $LabResults; Error = '' }
try { $null = . "$PSScriptRoot\$Phase.ps1" }
catch {
    $report.Error = $_.Exception.Message
    if ($LabCredential) { $report.Error = $report.Error.Replace($LabCredential.GetNetworkCredential().Password, '[redacted]') }
}
# Managed Run Command returns only the tail of stdout. Keep the whole envelope within 4 KB.
$packet = ConvertTo-LabPacket $report
if ($packet.Length -gt 3700) {
    foreach ($row in $LabResults) {
        if ($row.Detail.Length -gt 45) { $row.Detail = $row.Detail.Substring(0, 42) + '...' }
    }
    if ($report.Error.Length -gt 120) { $report.Error = $report.Error.Substring(0, 120) }
    $packet = ConvertTo-LabPacket $report
}
if ($packet.Length -gt 3700) { throw 'Report too large for managed command output.' }
"LABRESULT=$packet"
