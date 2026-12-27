# Windows PowerShell 5.1. Called only by the managed command wrapper.
[CmdletBinding()]
param(
    [ValidateSet('Prepare', 'PrepareEndpoint', 'Forest', 'Account', 'Ready', 'Peers', 'InstallHyperV', 'HyperVReady',
        'BeginSchema', 'EndSchema', 'AgingReady')][string]$Phase,
    [string]$LabId, [string]$SubscriptionId, [string]$Machine, [pscredential]$Credential
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot\Identity.ps1"
Assert-LabGuest -ComputerName $Machine -Id $LabId -Subscription $SubscriptionId
$domain = 'toolbox.test'
$system = Get-CimInstance Win32_ComputerSystem
$addresses = @{ DC01 = '10.77.0.4'; DC02 = '10.77.0.5'; SRV01 = '10.77.0.6' }
$nic = Get-NetIPAddress -IPAddress $addresses[$Machine] -AddressFamily IPv4
if ($system.DomainRole -notin 2, 3, 4, 5 -or -not $nic.InterfaceIndex) { throw 'Unexpected machine configuration.' }

function Wait-LabDirectory {
    param([int]$Count)
    $deadline = (Get-Date).AddMinutes(8)
    do {
        try {
            $root = Get-ADRootDSE -Server localhost
            $names = @(Get-ADDomainController -Server localhost -Filter * | ForEach-Object Name)
            if ($root.defaultNamingContext -eq 'DC=toolbox,DC=test' -and $names.Count -eq $Count -and
                'DC01' -in $names -and ($Count -eq 1 -or 'DC02' -in $names) -and (Get-SmbShare -Name SYSVOL)) { return }
        }
        catch { Write-Verbose 'Waiting for directory services.' }
        Start-Sleep -Seconds 10
    } while ((Get-Date) -lt $deadline)
    throw 'Directory readiness timed out.'
}

switch ($Phase) {
    { $_ -in 'Prepare','PrepareEndpoint' } {
        if ($Phase -eq 'PrepareEndpoint' -and $Machine -ne 'DC02') { throw 'Unexpected VPN member.' }
        if ($system.PartOfDomain) { throw 'Expected a fresh standalone server.' }
        $version = '7.7.1'
        $url = "https://github.com/PowerShell/PowerShell/releases/download/v$version/PowerShell-$version-win-x64.zip"
        $archive = "$PSScriptRoot\pwsh.zip"
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $archive -TimeoutSec 300
        if ((Get-FileHash $archive -Algorithm SHA256).Hash -ne '8f4c3878c8da9a5a599c23294fd585ab3c4269a4ec140cf18b7904cdca132a48') {
            throw 'PowerShell checksum mismatch.'
        }
        Expand-Archive -LiteralPath $archive -DestinationPath "$PSScriptRoot\pwsh"
        Remove-Item -LiteralPath $archive -Force
        Set-Service -Name seclogon -StartupType Automatic
        Start-Service -Name seclogon
        Enable-PSRemoting -Force -SkipNetworkProfileCheck
        $tools = @('RSAT-AD-PowerShell', 'GPMC', 'RSAT-DNS-Server')
        if ($Machine -in 'DC01', 'DC02' -and $Phase -eq 'Prepare') { $tools += 'AD-Domain-Services' }
        $installed = Install-WindowsFeature -Name $tools -IncludeManagementTools
        if (-not $installed.Success) { throw 'Failed to install Windows management tools.' }
        # Keep DHCP addressing on the NIC. Azure reserves its private address.
        Set-DnsClientServerAddress -InterfaceIndex $nic.InterfaceIndex -ServerAddresses '10.77.0.4'
    }
    Forest {
        if ($Machine -ne 'DC01' -or $system.PartOfDomain) { throw 'Refusing forest creation.' }
        if (-not $Credential) { throw 'Forest setup requires the protected recovery input.' }
        # A fresh Windows image may have an uninitialized local administrator password.
        $builtIn = Get-LocalUser | Where-Object { $_.SID.Value.EndsWith('-500') }
        if ($builtIn -and -not $builtIn.PasswordLastSet) {
            $bytes = New-Object byte[] 32
            $random = [Security.Cryptography.RandomNumberGenerator]::Create()
            try { $random.GetBytes($bytes) }
            finally { $random.Dispose() }
            $password = [securestring]::new()
            foreach ($c in ([Convert]::ToBase64String($bytes) + 'k8Z!').ToCharArray()) { $password.AppendChar($c) }
            try { Set-LocalUser -SID $builtIn.SID -Password $password }
            finally { $password.Dispose() }
        }
        Install-ADDSForest -DomainName $domain -DomainNetbiosName TOOLBOX -InstallDns -Force -NoRebootOnCompletion -SafeModeAdministratorPassword $Credential.Password
    }
    Account {
        if ($Machine -ne 'DC01' -or $system.Domain -ne $domain -or $system.DomainRole -ne 5) { throw 'Unexpected first DC.' }
        Wait-LabDirectory -Count 1
        Set-DnsServerForwarder -IPAddress '168.63.129.16'
        # The local VM provisioning account need not survive creation of the forest.
        $account = New-ADUser -Name suiteadmin -SamAccountName suiteadmin -Server localhost -PassThru -Enabled $true -AccountPassword $Credential.Password -AccountExpirationDate (Get-Date).AddHours(23)
        foreach ($group in 'Domain Admins', 'Enterprise Admins') {
            Add-ADGroupMember -Identity $group -Members $account -Server localhost -Confirm:$false
        }
    }
    Ready {
        if ($Machine -eq 'DC01' -or $system.Domain -ne $domain -or $system.DomainRole -ne 3 -or
            -not (Test-ComputerSecureChannel -Server "DC01.$domain")) { throw 'Domain join verification failed.' }
    }
    { $_ -in 'BeginSchema','EndSchema','AgingReady' } {
        if ($Machine -ne 'DC01' -or $system.Domain -ne $domain -or $system.DomainRole -ne 5) { throw 'Unexpected first DC.' }
        Wait-LabDirectory -Count 1
        if ($Phase -eq 'AgingReady') {
            if (-not (Test-Path -LiteralPath "$PSScriptRoot\age-$LabId.json")) { throw 'Missing aging fixture.' }
            return
        }
        $account = Get-ADUser -Identity suiteadmin -Server localhost
        if ($Phase -eq 'BeginSchema') {
            Add-ADGroupMember -Identity 'Schema Admins' -Members $account -Server localhost -Confirm:$false
        }
        else {
            Remove-ADGroupMember -Identity 'Schema Admins' -Members $account -Server localhost -Confirm:$false
        }
    }
    InstallHyperV {
        if ($Machine -ne 'SRV01' -or $system.Domain -ne $domain -or $system.DomainRole -ne 3) { throw 'Refusing Hyper-V installation.' }
        $role = Install-WindowsFeature -Name Hyper-V -IncludeManagementTools
        if (-not $role.Success) { throw 'Hyper-V installation failed on SRV01.' }
    }
    HyperVReady {
        if ($Machine -ne 'SRV01' -or $system.Domain -ne $domain -or $system.DomainRole -ne 3) { throw 'Unexpected Hyper-V host.' }
        (Get-Service -Name vmms).WaitForStatus('Running', [timespan]::FromMinutes(3))
        if (-not (Get-VMHost -ErrorAction Stop) -or @(Get-VM -ErrorAction Stop).Count) { throw 'Expected an empty Hyper-V host.' }
    }
    Peers {
        if ($Machine -notin 'DC01', 'DC02' -or $system.Domain -ne $domain -or $system.DomainRole -lt 4) {
            throw 'Domain controller promotion verification failed.'
        }
        Wait-LabDirectory -Count 2
        Set-DnsClientServerAddress -InterfaceIndex $nic.InterfaceIndex -ServerAddresses '10.77.0.4', '10.77.0.5'
    }
}
