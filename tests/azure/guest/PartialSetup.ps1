#Requires -Version 7.4
# This worker runs as the lab user from the portable PowerShell archive.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    $member = Get-CimInstance Win32_ComputerSystem
    if ($member.Domain -ne 'toolbox.test' -or $member.DomainRole -ne 3 -or
        $PSHOME -ne "$PSScriptRoot\pwsh" -or [Security.Principal.WindowsIdentity]::GetCurrent().Name -ne 'TOOLBOX\suiteadmin') {
        throw 'Setup checks require the disposable domain member and the portable lab worker.'
    }

    # Only reapply the same public GVLK on an already licensed Server 2025 Datacenter VM.
    # Do not change the KMS server or overwrite a retail, MAK or Azure Edition key.
    $publicKey = 'D764K-2NDRG-47T6Q-P8T8W-YP6DF'
    $version = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $filter = "ApplicationID = '55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL AND LicenseStatus = 1"
    $licensed = @(Get-CimInstance SoftwareLicensingProduct -Filter $filter)
    if ($version.EditionID -ne 'ServerDatacenter' -or $version.CurrentBuildNumber -ne '26100' -or
        $licensed.Count -ne 1 -or $licensed[0].PartialProductKey -ne $publicKey.Substring(24) -or
        $licensed[0].Description -notmatch 'VOLUME_KMSCLIENT') {
        Skip-LabCheck -Command 'Install-ProductKey' -Reason 'No existing activated Server 2025 Datacenter KMS client with the matching public key.'
    }
    else {
        Invoke-LabCheck -Command 'Install-ProductKey' -Detail 'Reinstalled the same public Server 2025 Datacenter KMS client key and verified activation and licensing.' -Test {
            $steps = @(Install-ProductKey -ProductKey $publicKey)
            Assert-Lab ($steps.Count -eq 2 -and $steps[0].Step -eq 'Install key' -and $steps[1].Step -eq 'Activate') 'Missing install or activation step.'
            Assert-Lab ($steps[0].Answer -match 'successfully' -and $steps[1].Answer -match 'successfully' -and
                ($steps.Answer -join ' ') -notmatch $publicKey) 'Windows did not confirm both operations or the response exposed the key.'
            $after = @(Get-CimInstance SoftwareLicensingProduct -Filter $filter)
            Assert-Lab ($after.Count -eq 1 -and $after[0].ID -eq $licensed[0].ID -and
                $after[0].PartialProductKey -eq $publicKey.Substring(24)) 'The expected Windows edition and KMS client key are not activated.'
        }
    }

    # Microsoft.SQLServer.2022.Express 16.0.1000.6, pinned to the Microsoft WinGet manifest.
    $installer = Join-Path $PSScriptRoot 'SQL2022-SSEI-Expr.exe'
    $uri = 'https://download.microsoft.com/download/29654887-7cde-4397-bba3-d7f087970845/SQL2022-SSEI-Expr.exe'
    try {
        Invoke-WebRequest -Uri $uri -MaximumRedirection 0 -OutFile $installer -TimeoutSec 120
    }
    catch {
        Skip-LabCheck -Command 'Get-SqlInstance' -Reason 'Microsoft SQL Server 2022 Express installer unavailable.'
        return
    }
    Invoke-LabCheck -Command 'Get-SqlInstance' -Detail 'Found a running SQL Server 2022 Express instance and checked its name, edition, version and patch level against setup.' -Test {
        $signature = Get-AuthenticodeSignature -LiteralPath $installer
        Assert-Lab ((Get-FileHash -LiteralPath $installer).Hash -eq 'E2B8E8AAD30D8B1A1922C6C0976C806F0A2E08D04B2DE100A9D70B9F94750BB1' -and
            $signature.Status -eq 'Valid' -and $signature.SignerCertificate.Subject -match '(^|, )O=Microsoft Corporation(,|$)') 'SQL Express installer signature or hash mismatch.'
        $arguments = '/IACCEPTSQLSERVERLICENSETERMS /ENU /ACTION=Install /quiet /InstallPath="C:\Program Files\Microsoft SQL Server"'
        $process = Start-Process -FilePath $installer -ArgumentList $arguments -PassThru -Wait
        Assert-Lab ($process.ExitCode -in 0, 3010) "SQL Express setup returned $($process.ExitCode)."
        (Get-Service -Name 'MSSQL$SQLEXPRESS').WaitForStatus('Running', [timespan]::FromMinutes(1))
        $setup = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL16.SQLEXPRESS\Setup'
        $row = @(Get-SqlInstance | Where-Object Instance -EQ SQLEXPRESS)
        Assert-Lab ($row.Count -eq 1 -and $row[0].ComputerName -eq 'SRV01' -and $row[0].Edition -like '*Express*' -and
            $row[0].Edition -eq $setup.Edition -and $row[0].Version -like '16.*' -and $row[0].Version -eq $setup.Version -and
            $row[0].PatchLevel -like '16.*' -and $row[0].PatchLevel -eq $setup.PatchLevel) 'SQL Server instance metadata did not match the installed engine.'
    }
}
