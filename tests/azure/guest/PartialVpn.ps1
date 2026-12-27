#Requires -Version 7.4
# DC02 is an ordinary member in the partial lab. Authenticate the endpoint before changing either peer.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    $member = Get-CimInstance -ClassName Win32_ComputerSystem
    $endpoint = 'dc02.toolbox.test'
    $addresses = @(Resolve-DnsName -Name $endpoint -Type A -DnsOnly | Where-Object Type -EQ A)
    if ($DomainName -ne 'toolbox.test' -or $member.Domain -ne $DomainName -or $member.DomainRole -ne 3 -or
        '10.77.0.6' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress -or
        $addresses.Count -ne 1 -or $addresses[0].IPAddress -ne '10.77.0.5') {
        throw 'Expected SRV01 and the private DC02 lab address.'
    }

    # Each peer issues a single short-lived certificate locally. Exchange only public root certificates.
    $newPair = {
        param($Label, $DnsName, $Usage)
        $ErrorActionPreference = 'Stop'
        $common = @{
            CertStoreLocation = 'Cert:\LocalMachine\My'; Type = 'Custom'; KeyExportPolicy = 'NonExportable'
            KeyAlgorithm = 'RSA'; KeyLength = 2048; HashAlgorithm = 'SHA256'; NotAfter = (Get-Date).AddHours(2)
        }
        $issuer = New-SelfSignedCertificate @common -Subject "CN=$Label" -KeyUsage CertSign, CRLSign -TextExtension '2.5.29.19={critical}{text}ca=1&pathlength=0'
        try {
            $leaf = New-SelfSignedCertificate @common -DnsName $DnsName -Signer $issuer -KeyUsage DigitalSignature, KeyEncipherment -TextExtension "2.5.29.37={text}$Usage"
            [pscustomobject]@{ Root = $issuer.RawData; Leaf = $leaf.Thumbprint }
        }
        finally { Remove-Item -LiteralPath "Cert:\LocalMachine\My\$($issuer.Thumbprint)" -DeleteKey }
    }
    $trustPair = {
        param($ClientPair, $ServerPair, $VpnName)
        $ErrorActionPreference = 'Stop'
        $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine')
        try {
            $store.Open('ReadWrite')
            foreach ($side in 'Client', 'Server') {
                $pair = if ($side -eq 'Client') { $ClientPair } else { $ServerPair }
                $root = [Security.Cryptography.X509Certificates.X509Certificate2]::new([byte[]]$pair.Root)
                if ($root.Subject -ne "CN=$VpnName-$side" -or $root.Subject -ne $root.Issuer) { throw 'Unexpected VPN test issuer.' }
                $store.Add($root)
            }
        }
        finally { $store.Dispose() }
    }
    $removePair = {
        param($VpnName)
        $ErrorActionPreference = 'Stop'
        $issuers = "CN=$VpnName-Client", "CN=$VpnName-Server"
        foreach ($cert in Get-ChildItem Cert:\LocalMachine\Root | Where-Object Subject -In $issuers) {
            Remove-Item -LiteralPath "Cert:\LocalMachine\Root\$($cert.Thumbprint)"
        }
        foreach ($cert in Get-ChildItem Cert:\LocalMachine\My | Where-Object Issuer -In $issuers) {
            Remove-Item -LiteralPath "Cert:\LocalMachine\My\$($cert.Thumbprint)" -DeleteKey
        }
    }

    # RRAS can still be starting when Install-RemoteAccess returns. A stop request during that
    # interval fails. Wait for service controls to be accepted, keeping the Win32 reason on failure.
    $setVpnService = {
        param([ValidateSet('Running', 'Stopped')][string]$Target)
        $ErrorActionPreference = 'Stop'
        $deadline = [datetime]::UtcNow.AddMinutes(5)
        $sent = $false
        $code = 'none'
        do {
            $service = Get-CimInstance -ClassName Win32_Service -Filter "Name='RemoteAccess'"
            if (-not $service) {
                if ($Target -eq 'Stopped') { return }
                throw 'RemoteAccess is missing after VPN installation.'
            }
            if ($service.State -eq $Target) { return }
            $method = if ($Target -eq 'Running' -and $service.State -eq 'Stopped') {
                if ($service.StartMode -eq 'Disabled') { throw 'RemoteAccess is still disabled after VPN installation.' }
                'StartService'
            }
            elseif ($Target -eq 'Stopped' -and $service.State -eq 'Running' -and $service.AcceptStop) {
                'StopService'
            }
            if ($method -and -not $sent) {
                $code = (Invoke-CimMethod -InputObject $service -MethodName $method).ReturnValue
                # A concurrent state change can reject a control (5), or already stop (6) or start (10) the service.
                if ($code -notin 0, 5, 6, 10) { throw "RemoteAccess $method returned $code while $($service.State)." }
                $sent = $code -eq 0
            }
            Start-Sleep -Seconds 2
        } while ([datetime]::UtcNow -lt $deadline)
        throw "RemoteAccess did not reach $Target. State $($service.State), accept stop $($service.AcceptStop), control $code, exit $($service.ExitCode)/$($service.ServiceSpecificExitCode)."
    }

    Invoke-LabCheck -Command 'Connect-VpnProfile' -Detail 'Opened a split-tunnel Windows IKEv2 VPN to the private member. Verified the connected profile, assigned address and unchanged default route.' -Test {
        $vpnName = "Toolbox-$LabId-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        $defaults = @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' | ForEach-Object { "$($_.InterfaceIndex)/$($_.NextHop)" })
        Assert-Lab ($defaults.Count -eq 1 -and -not (Get-VpnConnection) -and -not (Get-VpnConnection -AllUserConnection)) 'Expected a fresh client with one default route and no VPNs.'
        $session = New-PSSession -ComputerName $endpoint -Credential $LabCredential -Authentication Kerberos
        $verified = $installAttempted = $created = $false
        $problems = [Collections.Generic.List[string]]::new()
        $stage = 'Validate endpoint'
        try {
            Invoke-Command -Session $session -ArgumentList $LabId, $SubscriptionId -ScriptBlock {
                param($Id, $Subscription)
                $ErrorActionPreference = 'Stop'
                $expectedComputer = 'DC02'
                . 'C:\Program Files\ToolboxLab\Identity.ps1'
                Assert-LabGuest -ComputerName $expectedComputer -Id $Id -Subscription $Subscription
                $system = Get-CimInstance -ClassName Win32_ComputerSystem
                if ($system.DomainRole -ne 3 -or $system.Domain -ne 'toolbox.test' -or
                    '10.77.0.5' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress -or
                    (Get-WindowsFeature -Name DirectAccess-VPN).InstallState -ne 'Available') {
                    throw 'Refusing to configure an existing VPN or a server other than the disposable DC02 member.'
                }
            }
            $verified = $true
            $stage = 'Prepare VPN certificates'
            $client = & $newPair "$vpnName-Client" 'srv01.toolbox.test' '1.3.6.1.5.5.7.3.2'
            $server = Invoke-Command -Session $session -ScriptBlock $newPair -ArgumentList "$vpnName-Server", $endpoint, '1.3.6.1.5.5.7.3.1,1.3.6.1.5.5.8.2.2'
            & $trustPair $client $server $vpnName
            Invoke-Command -Session $session -ScriptBlock $trustPair -ArgumentList $client, $server, $vpnName
            $stage = 'Install VPN role'
            $installAttempted = $true
            Invoke-Command -Session $session -ScriptBlock {
                $ErrorActionPreference = 'Stop'
                $role = Install-WindowsFeature -Name DirectAccess-VPN -IncludeManagementTools
                if (-not $role.Success -or $role.RestartNeeded -eq 'Yes') {
                    throw "DirectAccess-VPN returned $($role.ExitCode), restart required $($role.RestartNeeded)."
                }
                Import-Module RemoteAccess
                # The address pool is outside the management VNet. No public address, NAT or default route.
                $null = Install-RemoteAccess -VpnType Vpn -IPAddressRange '192.0.2.10', '192.0.2.19' -Confirm:$false
            }
            $stage = 'Start RRAS'
            Invoke-Command -Session $session -ScriptBlock $setVpnService -ArgumentList Running
            $stage = 'Configure certificate authentication'
            Invoke-Command -Session $session -ArgumentList $vpnName, $server.Leaf -ScriptBlock {
                param($VpnName, $Thumbprint)
                $ErrorActionPreference = 'Stop'
                $issuer = @(Get-ChildItem Cert:\LocalMachine\Root | Where-Object Subject -EQ "CN=$VpnName-Client")
                $leaf = Get-Item -LiteralPath "Cert:\LocalMachine\My\$Thumbprint"
                if ($issuer.Count -ne 1 -or -not $leaf.HasPrivateKey) { throw 'Missing VPN client issuer or server private key.' }
                $null = Set-VpnAuthProtocol -UserAuthProtocolAccepted Certificate -RootCertificateNameToAccept $issuer[0] -TunnelAuthProtocolsAdvertised Certificates -CertificateAdvertised $leaf
            }
            $stage = 'Restart RRAS'
            foreach ($target in 'Stopped', 'Running') {
                Invoke-Command -Session $session -ScriptBlock $setVpnService -ArgumentList $target
            }
            $stage = 'Create client profile'
            $issuer = Get-ChildItem Cert:\LocalMachine\Root | Where-Object Subject -EQ "CN=$vpnName-Client"
            if (-not $issuer) { throw 'Missing VPN machine certificate issuer.' }
            Add-VpnConnection -Name $vpnName -ServerAddress $endpoint -TunnelType Ikev2 -AuthenticationMethod MachineCertificate -MachineCertificateIssuerFilter $issuer -EncryptionLevel Required -SplitTunneling -Force
            $created = $true
            $before = Get-VpnConnection -Name $vpnName
            Assert-Lab ($before.SplitTunneling -and $before.ConnectionStatus -eq 'Disconnected' -and $before.ServerAddress -eq $endpoint) 'Unexpected Windows VPN profile.'
            $stage = 'Connect and verify VPN'
            $result = Connect-VpnProfile -ProfileName $vpnName
            $deadline = (Get-Date).AddSeconds(30)
            do {
                $current = Get-VpnConnection -Name $vpnName
                $address = @(Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.InterfaceAlias -eq $vpnName -and $_.IPAddress -match '^192\.0\.2\.1\d$' })
                if ($current.ConnectionStatus -eq 'Connected' -and $address.Count -eq 1) { break }
                Start-Sleep -Seconds 1
            } until ((Get-Date) -ge $deadline)
            Assert-Lab ($result.Name -eq $vpnName -and $result.Status -eq 'Connected' -and $current.ConnectionStatus -eq 'Connected' -and $address.Count -eq 1) 'Windows did not establish the lab IKEv2 tunnel with the expected address.'
            $after = @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' | ForEach-Object { "$($_.InterfaceIndex)/$($_.NextHop)" })
            Assert-Lab ($after.Count -eq 1 -and $after[0] -eq $defaults[0]) 'Unexpected default route during the VPN connection.'
        }
        catch { $problems.Add("$stage failed. $($_.Exception.Message)") }
        finally {
            # Keep the original error first in the size-limited report. Attempt every cleanup independently.
            if ($created) {
                try {
                    if ((Get-VpnConnection -Name $vpnName).ConnectionStatus -ne 'Disconnected') {
                        $null = Invoke-NativeTool rasdial.exe $vpnName, '/disconnect'
                    }
                }
                catch { $problems.Add("Disconnect failed. $($_.Exception.Message)") }
                try { Remove-VpnConnection -Name $vpnName -Force }
                catch { $problems.Add("Remove profile failed. $($_.Exception.Message)") }
            }
            if ($installAttempted) {
                try { Invoke-Command -Session $session -ScriptBlock $setVpnService -ArgumentList Stopped }
                catch { $problems.Add("Stop RRAS failed. $($_.Exception.Message)") }
            }
            if ($verified) {
                try { & $removePair $vpnName }
                catch { $problems.Add("Remove client certificates failed. $($_.Exception.Message)") }
                try { Invoke-Command -Session $session -ScriptBlock $removePair -ArgumentList $vpnName }
                catch { $problems.Add("Remove server certificates failed. $($_.Exception.Message)") }
            }
            try { Remove-PSSession -Session $session }
            catch { $problems.Add("Close remoting session failed. $($_.Exception.Message)") }
        }
        if ($problems.Count) { throw ($problems -join ' | ') }
    }
}
