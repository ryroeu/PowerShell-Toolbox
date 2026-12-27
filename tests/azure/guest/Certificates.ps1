#Requires -Version 7.4
# The enterprise CA and its keys live only in this disposable forest. Teardown destroys the entire lab.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or $LabId -cnotmatch '^[a-f0-9]{12}$') {
        throw 'Certificate enrollment requires the disposable SRV01 member and a valid lab ID.'
    }
    $member = Get-CimInstance -ClassName Win32_ComputerSystem
    if ($member.DomainRole -ne 3 -or $member.Domain -ne $DomainName -or '10.77.0.6' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'Refusing to install a lab CA on an unexpected computer.'
    }

    Invoke-LabCheck -Command 'Request-DomainCertificate' -Detail 'Verified a new Machine certificate, private key, SRV01 DNS name and server authentication chain to the disposable enterprise root.' -Test {
        $controllers = "dc01.$DomainName", "dc02.$DomainName"
        $domain = Get-ADDomain -Server $controllers[0] -Identity $DomainName -ErrorAction Stop
        Assert-Lab -Condition ($domain.Forest -eq $DomainName -and $domain.DistinguishedName -eq 'DC=toolbox,DC=test') -Message 'The lab must be the forest root.'
        $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        foreach ($rid in 512, 519) {
            $group = [Security.Principal.SecurityIdentifier]::new("$($domain.DomainSID.Value)-$rid")
            Assert-Lab -Condition ($principal.IsInRole($group)) -Message 'Enterprise CA setup requires the active lab Domain Admins and Enterprise Admins memberships.'
        }

        $enrollment = @{
            LDAPFilter = '(objectClass=pKIEnrollmentService)'
            SearchBase = "CN=Configuration,$($domain.DistinguishedName)"
            Properties = 'dNSHostName', 'certificateTemplates'
            ErrorAction = 'Stop'
        }
        foreach ($dc in $controllers) {
            Assert-Lab -Condition (@(Get-ADObject @enrollment -Server $dc).Count -eq 0) -Message "$dc already lists an enterprise CA. A fresh forest is required."
        }
        $feature = Get-WindowsFeature -Name ADCS-Cert-Authority -ErrorAction Stop
        Assert-Lab -Condition ($feature.InstallState -eq 'Available') -Message 'Refusing to configure an existing CA or download a missing role payload.'
        $installed = Install-WindowsFeature -Name ADCS-Cert-Authority -IncludeManagementTools -ErrorAction Stop
        Assert-Lab -Condition ($installed.Success -and "$($installed.RestartNeeded)" -ne 'Yes') -Message 'The local CA role did not install without a restart.'

        # Use the inbox Windows PowerShell deployment modules without changing the toolbox enrollment path.
        Import-Module -Name ADCSDeployment, ADCSAdministration -UseWindowsPowerShell -WarningAction SilentlyContinue -ErrorAction Stop
        $caName = "Toolbox-$LabId-CA"
        $provider = 'RSA#Microsoft Software Key Storage Provider'
        $setup = Install-AdcsCertificationAuthority -CAType EnterpriseRootCA -CACommonName $caName -CryptoProviderName $provider -HashAlgorithmName SHA256 -KeyLength 2048 -Force -ErrorAction Stop
        Assert-Lab -Condition (-not $setup.ErrorId) -Message "CA configuration failed. $($setup.ErrorString)"
        (Get-Service -Name CertSvc -ErrorAction Stop).WaitForStatus('Running', [timespan]::FromSeconds(60))
        # CertSvc can report Running before the CA answers RPC. Retry this read only.
        $deadline = [datetime]::UtcNow.AddMinutes(2)
        while ($true) {
            try {
                $templates = @(Get-CATemplate -ErrorAction Stop)
                break
            }
            catch {
                if ($_.Exception.Message -notmatch '0x800706ba|RPC_S_SERVER_UNAVAILABLE' -or [datetime]::UtcNow -ge $deadline) { throw }
                Start-Sleep -Seconds 3
            }
        }
        Assert-Lab -Condition ($templates.Count -gt 0) -Message 'The CA returned no templates.'

        # Policy discovery may use either controller. Do not retry enrollment and accidentally issue multiple certificates.
        $deadline = [datetime]::UtcNow.AddMinutes(2)
        do {
            $ready = $true
            foreach ($dc in $controllers) {
                $published = @(Get-ADObject @enrollment -Server $dc)
                if ($published.Count -ne 1 -or $published[0].Name -ne $caName -or $published[0].dNSHostName -ne "srv01.$DomainName" -or
                    'Machine' -notin $published[0].certificateTemplates -or 'WebServer' -notin $published[0].certificateTemplates) { $ready = $false }
            }
            if ($ready) { break }
            Start-Sleep -Seconds 3
        } while ([datetime]::UtcNow -lt $deadline)
        Assert-Lab -Condition $ready -Message 'Both controllers must see the new CA, Machine for enrollment and WebServer for the audits.'

        $store = 'Cert:\LocalMachine\My'
        $before = @(Get-ChildItem -LiteralPath $store -ErrorAction Stop)
        $roots = @($before | Where-Object { $_.HasPrivateKey -and $_.Subject -eq $_.Issuer -and $_.GetNameInfo('SimpleName', $false) -eq $caName })
        Assert-Lab -Condition ($roots.Count -eq 1) -Message 'The local machine did not have the expected lab root certificate.'
        # LocalMachine enrollment uses SRV01's computer identity. Keep the default template permissions.
        $name = "srv01.$DomainName"
        $issued = Request-DomainCertificate -Template Machine -DnsName $name -Store $store -ErrorAction Stop
        Assert-Lab -Condition ($issued.Status -eq 'Issued' -and $issued.Thumbprint -match '^[0-9A-F]{40}$') -Message "The request was not issued. Status was $($issued.Status)."
        Assert-Lab -Condition ($issued.Thumbprint -notin $before.Thumbprint) -Message 'The toolbox returned a pre-existing certificate.'
        $leaf = Get-Item -LiteralPath "$store\$($issued.Thumbprint)" -ErrorAction Stop
        Assert-Lab -Condition ($leaf.HasPrivateKey -and $leaf.GetNameInfo('DnsName', $false) -eq $name -and $issued.Subject -eq $leaf.Subject) -Message 'Incorrect certificate subject or missing private key.'
        Assert-Lab -Condition ($issued.Expires -eq $leaf.NotAfter -and $leaf.NotAfter -gt (Get-Date)) -Message 'The certificate lifetime did not match the toolbox result.'
        $san = $leaf.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.17' }
        Assert-Lab -Condition ($null -ne $san) -Message 'The issued certificate has no subject alternative name extension.'
        $dnsNames = @([Security.Cryptography.X509Certificates.X509SubjectAlternativeNameExtension]::new($san.RawData, $san.Critical).EnumerateDnsNames())
        Assert-Lab -Condition ($name -in $dnsNames) -Message 'The issued certificate omitted the member DNS name.'

        # Verify the signatures against just this root, without fetching issuers or revocation data.
        $chain = [Security.Cryptography.X509Certificates.X509Chain]::new()
        try {
            $chain.ChainPolicy.TrustMode = 'CustomRootTrust'
            $chain.ChainPolicy.RevocationMode = 'NoCheck'
            $chain.ChainPolicy.DisableCertificateDownloads = $true
            $null = $chain.ChainPolicy.CustomTrustStore.Add($roots[0])
            $null = $chain.ChainPolicy.ApplicationPolicy.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'))
            Assert-Lab -Condition ($chain.Build($leaf) -and $chain.ChainElements.Count -eq 2) -Message 'Server authentication did not validate against the lab root.'
        }
        finally { $chain.Dispose() }
    }
}
