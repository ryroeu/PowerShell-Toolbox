#Requires -Version 7.4
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    if (-not $IsWindows -or $env:COMPUTERNAME -ne $expectedComputer -or $DomainName -ne 'toolbox.test' -or $LabId -cnotmatch '^[a-f0-9]{12}$') {
        throw 'Network snippets require the disposable SRV01 member and a valid lab ID.'
    }
    $member = Get-CimInstance -ClassName Win32_ComputerSystem
    $ips = @(Get-NetIPAddress -AddressFamily IPv4 | ForEach-Object IPAddress)
    if ($member.DomainRole -ne 3 -or $member.Domain -ne $DomainName -or '10.77.0.6' -notin $ips -or ($ips -like '203.0.113.*') -or ($ips -like '198.51.100.*')) {
        throw 'Unexpected domain, member role or local address.'
    }
    $dc = "dc01.$DomainName"
    $controllers = [ordered]@{ $dc = '10.77.0.4'; "dc02.$DomainName" = '10.77.0.5' }
    foreach ($server in $controllers.Keys) {
        $dcIPs = @(Resolve-DnsName -Name $server -Type A -DnsOnly | Where-Object Type -EQ A | ForEach-Object IPAddress)
        if ($dcIPs.Count -ne 1 -or $dcIPs[0] -ne $controllers[$server]) { throw "Unexpected address for $server." }
    }

    function Test-MemberRegistration {
        $deadline = (Get-Date).AddSeconds(60)
        do {
            $addresses = @(Get-DnsServerResourceRecord -ComputerName $dc -ZoneName $DomainName -RRType A |
                Where-Object HostName -EQ $expectedComputer | ForEach-Object { "$($_.RecordData.IPv4Address)" })
            if ('10.77.0.6' -in $addresses) { return $true }
            Start-Sleep -Seconds 3
        } while ((Get-Date) -lt $deadline)
        return $false
    }

    $zone = "snippets-$LabId.test"
    $dns = @{ ComputerName = $dc; ZoneName = $zone }
    $storeName = "SnippetLab$LabId"
    $storePath = "Cert:\LocalMachine\$storeName"
    $fixtures = @{ ZoneCreated = $false; StoreCreated = $false }
    $scratch = (New-Item -ItemType Directory -Path (Join-Path $env:TEMP "snippets-$LabId-$([guid]::NewGuid())")).FullName
    try {
        Skip-LabCheck -Command 'DNS/AddCAARecord2AzureDNS.ps1' -Reason 'No Azure DNS zone or Azure account is provided to guests.'
        Invoke-LabCheck -Command 'DNS/DNSExportZoneRecords.ps1' -Test {
            Add-DnsServerPrimaryZone -ComputerName $dc -Name $zone -ReplicationScope Domain -DynamicUpdate None -ErrorAction Stop
            $fixtures.ZoneCreated = $true
            Add-DnsServerResourceRecordA @dns -Name 'seed' -IPv4Address '192.0.2.9'
            $csv = Join-Path $scratch 'zone.csv'
            $rows = @(Invoke-SnippetFile -Path 'DNS/DNSExportZoneRecords.ps1' -Parameters @{ ComputerName = $dc; OutputPath = $csv })
            $saved = @(Import-Csv -LiteralPath $csv)
            $seed = @($saved | Where-Object { $_.ZoneName -eq $zone -and $_.HostName -eq 'seed' -and $_.RecordType -eq 'A' })
            Assert-Lab -Condition ($rows.Count -eq $saved.Count -and $seed.Count -eq 1 -and $seed[0].RecordData -eq '192.0.2.9') -Message 'The exported records did not match the seed A record.'
        }

        if ($fixtures.ZoneCreated) {
            Invoke-LabCheck -Command 'DNS/CreateDNSAppLoadBal.ps1' -Test {
                Add-DnsServerResourceRecordA @dns -Name 'web' -IPv4Address '192.0.2.99'
                $null = Invoke-SnippetFile -Path 'DNS/CreateDNSAppLoadBal.ps1' -Parameters @{
                    ZoneName = $zone; RecordName = 'web'; DnsServer = $dc; IPv4 = '192.0.2.10', '192.0.2.11'; TTL = 90; ReplaceExisting = $true
                }
                $records = @(Get-DnsServerResourceRecord @dns -Name 'web' -RRType A)
                $addresses = @($records | ForEach-Object { "$($_.RecordData.IPv4Address)" } | Sort-Object)
                Assert-Lab -Condition (($addresses -join ',') -eq '192.0.2.10,192.0.2.11') -Message 'Replacement did not leave exactly the requested addresses.'
                Assert-Lab -Condition (-not ($records | Where-Object { $_.TimeToLive.TotalSeconds -ne 90 })) -Message 'Incorrect round-robin TTL.'
            }

            Invoke-LabCheck -Command 'DNS/CreateDNSAppLoadBalGeo.ps1' -Test {
                $csv = Join-Path $scratch 'bulk.csv'
                @(
                    'ZoneName,RecordName,IPv4,IPv6,TTL'
                    "$zone,bulk,192.0.2.21,,120"
                    "$zone,BULK,,2001:db8::21,120"
                    "$zone,extra,192.0.2.22,,120"
                ) | Set-Content -LiteralPath $csv
                Add-DnsServerResourceRecordA @dns -Name 'bulk' -IPv4Address '192.0.2.99'
                $null = Invoke-SnippetFile -Path 'DNS/CreateDNSAppLoadBalGeo.ps1' -Parameters @{
                    Csv = $csv; DnsServer = $dc; ReplaceExisting = $true; StopOnError = $true
                }
                $bulk = @(Get-DnsServerResourceRecord @dns -Name 'bulk')
                $v4 = $bulk | Where-Object RecordType -EQ 'A'
                $v6 = $bulk | Where-Object RecordType -EQ 'AAAA'
                $extra = Get-DnsServerResourceRecord @dns -Name 'extra' -RRType A
                Assert-Lab -Condition ($bulk.Count -eq 2 -and "$($extra.RecordData.IPv4Address)" -eq '192.0.2.22') -Message 'The bulk plan omitted or duplicated records.'
                Assert-Lab -Condition ("$($v4.RecordData.IPv4Address)" -eq '192.0.2.21' -and "$($v6.RecordData.IPv6Address)" -eq '2001:db8::21') -Message 'The split A and AAAA rows did not merge.'
                Assert-Lab -Condition ($v4.TimeToLive.TotalSeconds -eq 120 -and $v6.TimeToLive.TotalSeconds -eq 120) -Message 'The merged records did not use the requested TTL.'
            }

            Invoke-LabCheck -Command 'DNS/DNSRemoveDCRecords.ps1' -Test {
                Add-DnsServerResourceRecordA @dns -Name 'retired' -IPv4Address '192.0.2.40'
                Add-DnsServerResourceRecordCName @dns -Name 'retired-alias' -HostNameAlias "retired.$zone."
                Add-DnsServerResourceRecordA @dns -Name 'keep' -IPv4Address '192.0.2.41'
                Invoke-SnippetFile -Path 'DNS/DNSRemoveDCRecords.ps1' -Parameters @{
                    ComputerName = $dc; ZoneName = $zone; DomainControllerName = "retired.$zone"; IPAddress = '192.0.2.40'
                }
                $remaining = @(Get-DnsServerResourceRecord @dns | ForEach-Object HostName)
                Assert-Lab -Condition ('keep' -in $remaining -and 'retired' -notin $remaining -and 'retired-alias' -notin $remaining) -Message 'Incorrect removal of synthetic records.'
            }

            Invoke-LabCheck -Command 'DNS/DNSRemoveStaleRecords.ps1' -Test {
                Add-DnsServerResourceRecordA @dns -Name 'fixed' -IPv4Address '192.0.2.42'
                Add-DnsServerResourceRecordA @dns -Name 'fresh' -IPv4Address '192.0.2.43' -AgeRecord
                Invoke-SnippetFile -Path 'DNS/DNSRemoveStaleRecords.ps1' -Parameters @{ ComputerName = $dc; ZoneName = $zone; OlderThanDays = 1 }
                $fixed = Get-DnsServerResourceRecord @dns -Name 'fixed' -RRType A
                $fresh = Get-DnsServerResourceRecord @dns -Name 'fresh' -RRType A
                Assert-Lab -Condition (-not $fixed.Timestamp -and $fresh.Timestamp -gt (Get-Date).AddDays(-1)) -Message 'Static and recent records must survive.'
            } -Detail 'Static and fresh records only. No aged record was available.'
        }
        else {
            foreach ($path in 'DNS/CreateDNSAppLoadBal.ps1', 'DNS/CreateDNSAppLoadBalGeo.ps1', 'DNS/DNSRemoveDCRecords.ps1', 'DNS/DNSRemoveStaleRecords.ps1') {
                Skip-LabCheck -Command $path -Reason 'The disposable DNS zone could not be created.'
            }
        }

        Invoke-LabCheck -Command 'DNS/DNSFlushRegister.ps1' -Test {
            Invoke-SnippetFile -Path 'DNS/DNSFlushRegister.ps1' -Parameters @{}
            Assert-Lab -Condition (Test-MemberRegistration) -Message 'The SRV01 A record was missing after the cache flush and registration request.'
        } -Detail 'Checked SRV01 after requesting registration. The record may have existed already.'
        Invoke-LabCheck -Command 'DNS/DNSRegister.ps1' -Test {
            Invoke-SnippetFile -Path 'DNS/DNSRegister.ps1' -Parameters @{}
            Assert-Lab -Condition (Test-MemberRegistration) -Message 'The SRV01 A record was missing after the registration request.'
        } -Detail 'Checked SRV01 after requesting registration. The record may have existed already.'

        # Restrict DHCP operations to the pre-provisioned lab server. No client requests or renewals.
        $scopeId = '198.51.100.0'
        $scopeName = "tbx-$LabId"
        $dhcpReady = $false
        if ((Get-Service -Name DHCPServer -ErrorAction SilentlyContinue).Status -eq 'Running') {
            $scopes = @(Get-DhcpServerv4Scope)
            $dhcpReady = $scopes.Count -eq 1 -and "$($scopes[0].ScopeId)" -eq $scopeId -and $scopes[0].Name -eq $scopeName
        }
        if ($dhcpReady) {
            Invoke-LabCheck -Command 'DHCP/CreateDHCP.ps1' -Test {
                $definition = @{
                    Name = "snippets-$LabId"; StartRange = '203.0.113.1'; EndRange = '203.0.113.80'; SubnetMask = '255.255.255.0'
                    Router = '203.0.113.1'; ExclusionStart = '203.0.113.1'; ExclusionEnd = '203.0.113.9'
                }
                $null = Invoke-SnippetFile -Path 'DHCP/CreateDHCP.ps1' -Parameters @{
                    ComputerName = $expectedComputer; DnsName = "srv01.$DomainName"; IPAddress = '10.77.0.6'
                    DnsDomain = $DomainName; DnsServer = @($controllers.Values); Scope = @($definition)
                }
                $created = Get-DhcpServerv4Scope -ScopeId '203.0.113.0'
                $range = Get-DhcpServerv4ExclusionRange -ScopeId '203.0.113.0'
                $router = Get-DhcpServerv4OptionValue -ScopeId '203.0.113.0' -OptionId 3
                Assert-Lab -Condition ($created.Name -eq $definition.Name -and $created.State -eq 'Active') -Message 'The second documentation scope was not active.'
                Assert-Lab -Condition ("$($range.StartRange)" -eq $definition.ExclusionStart -and "$($range.EndRange)" -eq $definition.ExclusionEnd) -Message 'Incorrect DHCP exclusion.'
                Assert-Lab -Condition (($router.Value -join ',') -eq $definition.Router) -Message 'Incorrect router option.'
            } -Detail 'Created a TEST-NET-3 scope on the existing lab DHCP role.'

            Invoke-LabCheck -Command 'DHCP/DHCPExportXML.ps1' -Test {
                $xml = Join-Path $scratch 'configuration.xml'
                $file = Invoke-SnippetFile -Path 'DHCP/DHCPExportXML.ps1' -Parameters @{ Path = $xml; ScopeId = $scopeId }
                Assert-Lab -Condition ($file.FullName -eq $xml -and $file.Length -gt 0) -Message 'The server configuration export was missing.'
                $document = [xml]::new()
                $document.Load($xml)
                $exported = $document.SelectNodes("//*[local-name()='Scope']")
                Assert-Lab -Condition ($exported.Count -eq 1 -and $exported[0].ScopeId -eq $scopeId -and $exported[0].Name -eq $scopeName) -Message 'Incorrect DHCP scope filter in XML.'
            }

            Invoke-LabCheck -Command 'DHCP/GetDHCPLeases.ps1' -Test {
                $source = @(Get-DhcpServerv4Lease -ScopeId $scopeId -AllLeases | ForEach-Object { "$($_.IPAddress)" } | Sort-Object)
                $xml = Join-Path $scratch 'leases.xml'
                $file = Invoke-SnippetFile -Path 'DHCP/GetDHCPLeases.ps1' -Parameters @{ Path = $xml; ScopeId = $scopeId }
                Assert-Lab -Condition ($file.FullName -eq $xml -and $file.Length -gt 0) -Message 'No DHCP lease XML was produced.'
                $document = [xml]::new()
                $document.Load($xml)
                $scope = $document.SelectSingleNode("//*[local-name()='Scope' and *[local-name()='ScopeId' and text()='$scopeId']]")
                Assert-Lab -Condition ($null -ne $scope) -Message 'The DHCP lease export omitted the selected scope.'
                $saved = @($scope.SelectNodes(".//*[local-name()='Lease']/*[local-name()='IPAddress']") | ForEach-Object InnerText | Sort-Object)
                Assert-Lab -Condition (($source -join ',') -eq ($saved -join ',')) -Message 'The exported leases differed from the server.'
            } -Detail 'Compared XML with the synthetic scope, which can be empty. No broadcast clients.'
        }
        else {
            foreach ($path in 'DHCP/CreateDHCP.ps1', 'DHCP/DHCPExportXML.ps1', 'DHCP/GetDHCPLeases.ps1') {
                Skip-LabCheck -Command $path -Reason 'The expected lab DHCP service or scope is unavailable.'
            }
        }

        Skip-LabCheck -Command 'CertManagement/CertDeleteExpired_Linux.ps1' -Reason 'Linux certificate files are not available on SRV01.'
        Skip-LabCheck -Command 'CertManagement/CertGetExpired_Linux.ps1' -Reason 'Linux certificate files are not available on SRV01.'
        Skip-LabCheck -Command 'CertManagement/CertDeleteExpired_Mac.ps1' -Reason 'Requires a macOS keychain.'
        Skip-LabCheck -Command 'CertManagement/CertGetExpired_Mac.ps1' -Reason 'Requires a macOS keychain.'
        Skip-LabCheck -Command 'CertManagement/GetSelfSignedCert.ps1' -Reason 'Requires an external Microsoft Graph application and tenant credentials.'
        Skip-LabCheck -Command 'CertManagement/NewCertificateOnRemotePC.ps1' -Reason 'Defines a function that changes the remote RDP binding. No RDP changes in this suite.'
        Skip-LabCheck -Command 'CertManagement/NewX509Certificate.ps1' -Reason 'Defines a function only and creates a machine key with an unprotected PFX.'

        $selfName = "snippet-$LabId.$DomainName"
        $userStore = 'Cert:\CurrentUser\My'
        Invoke-LabCheck -Command 'CertManagement/NewSelfSignedCert.ps1' -Test {
            $before = @(Get-ChildItem -LiteralPath $userStore | ForEach-Object Thumbprint)
            $issued = Invoke-SnippetFile -Path 'CertManagement/NewSelfSignedCert.ps1' -Parameters @{
                DnsName = $selfName; ValidMonths = 1; FriendlyName = "Snippet-$LabId"; CertStoreLocation = $userStore
            }
            Assert-Lab -Condition ($issued.Thumbprint -match '^[0-9A-F]{40}$' -and $issued.Thumbprint -notin $before) -Message 'No new self-signed certificate was returned.'
            $cert = Get-Item -LiteralPath "$userStore\$($issued.Thumbprint)"
            Assert-Lab -Condition ($cert.Subject -eq "CN=$selfName" -and $cert.Issuer -eq $cert.Subject -and $cert.HasPrivateKey) -Message 'Unexpected self-signed certificate or key.'
            Assert-Lab -Condition ($cert.NotAfter -gt (Get-Date).AddDays(25) -and $cert.NotAfter -lt (Get-Date).AddDays(33)) -Message 'Unexpected certificate lifetime.'
            $fixtures.Self = $cert
        }

        if ($fixtures.Self) {
            Invoke-LabCheck -Command 'CertManagement/CertExportSelfSigned.ps1' -Test {
                $pfx = Join-Path $scratch 'test.pfx'
                $password = [securestring]::new()
                try {
                    foreach ($character in [guid]::NewGuid().ToString('N').ToCharArray()) { $password.AppendChar($character) }
                    $password.MakeReadOnly()
                    $null = Invoke-SnippetFile -Path 'CertManagement/CertExportSelfSigned.ps1' -Parameters @{
                        Certificate = $fixtures.Self; FilePath = $pfx; Password = $password
                    }
                    $copy = [Security.Cryptography.X509Certificates.X509Certificate2]::new($pfx, $password, 'EphemeralKeySet')
                    try { Assert-Lab -Condition ($copy.HasPrivateKey -and $copy.Thumbprint -eq $fixtures.Self.Thumbprint) -Message 'The PFX did not round-trip the test key and certificate.' }
                    finally { $copy.Dispose() }
                }
                finally {
                    $password.Dispose()
                    if (Test-Path -LiteralPath $pfx) { Remove-Item -LiteralPath $pfx -Force }
                }
            }

            Invoke-LabCheck -Command 'CertManagement/CertCheckRemoteEndpoint.ps1' -Test {
                # Only this loopback listener is reachable. Its DNS certificate deliberately does not cover 127.0.0.1.
                $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
                $worker = [powershell]::Create()
                try {
                    $listener.Start()
                    $null = $worker.AddScript({
                        param($Socket, $Certificate)
                        $pending = $Socket.AcceptTcpClientAsync()
                        if (-not $pending.Wait(15000)) { throw 'The loopback TLS client did not connect.' }
                        $client = $pending.Result
                        $stream = [Net.Security.SslStream]::new($client.GetStream())
                        try {
                            $stream.ReadTimeout = $stream.WriteTimeout = 10000
                            $stream.AuthenticateAsServer($Certificate)
                        }
                        finally { $stream.Dispose(); $client.Dispose() }
                    }).AddArgument($listener).AddArgument($fixtures.Self)
                    $run = $worker.BeginInvoke()
                    $row = Invoke-SnippetFile -Path 'CertManagement/CertCheckRemoteEndpoint.ps1' -Parameters @{
                        Endpoint = "127.0.0.1:$($listener.LocalEndpoint.Port)"; TimeoutSeconds = 10
                    }
                    $null = $worker.EndInvoke($run)
                    Assert-Lab -Condition (-not $worker.HadErrors -and $row.Thumbprint -eq $fixtures.Self.Thumbprint) -Message 'The client did not read the loopback TLS certificate.'
                    Assert-Lab -Condition ($row.Status -eq 'WrongName' -and 'NameMismatch' -in $row.Problems) -Message 'The endpoint name mismatch was missed.'
                }
                finally { $listener.Stop(); $worker.Dispose() }
            } -Detail 'Loopback-only TLS with a disposable certificate and intentional host-name mismatch.'
        }
        else {
            foreach ($path in 'CertManagement/CertExportSelfSigned.ps1', 'CertManagement/CertCheckRemoteEndpoint.ps1') {
                Skip-LabCheck -Command $path -Reason 'The disposable self-signed certificate was unavailable.'
            }
        }

        # Never pass a system trust or personal store to the cleanup snippet.
        if (Test-Path -LiteralPath $storePath) { throw 'The disposable certificate store already exists.' }
        $null = New-Item -Path $storePath -ErrorAction Stop
        $fixtures.StoreCreated = $true
        $store = [Security.Cryptography.X509Certificates.X509Store]::new($storeName, 'LocalMachine')
        $key = [Security.Cryptography.RSA]::Create(2048)
        try {
            $store.Open('ReadWrite, OpenExistingOnly')
            $now = [DateTimeOffset]::UtcNow
            foreach ($days in -2, 5, 90) {
                $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
                    "CN=day$days-$LabId.test", $key, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1
                )
                $generated = $request.CreateSelfSigned($now.AddDays(-7), $now.AddDays($days))
                try {
                    $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new($generated.RawData)
                    try {
                        $fixtures[$days] = $public.Thumbprint
                        if ($days -eq 90) { [IO.File]::WriteAllBytes((Join-Path $scratch 'import.cer'), $public.RawData) }
                        else { $store.Add($public) }
                    }
                    finally { $public.Dispose() }
                }
                finally { $generated.Dispose() }
            }
        }
        finally { $store.Dispose(); $key.Dispose() }

        Invoke-LabCheck -Command 'CertManagement/CertImportLM.ps1' -Test {
            $null = Invoke-SnippetFile -Path 'CertManagement/CertImportLM.ps1' -Parameters @{
                FilePath = Join-Path $scratch 'import.cer'; CertStoreLocation = $storePath
            }
            $stored = Get-Item -LiteralPath "$storePath\$($fixtures[90])"
            Assert-Lab -Condition ($stored.Subject -eq "CN=day90-$LabId.test" -and -not $stored.HasPrivateKey) -Message 'The public certificate did not arrive in the disposable store.'
        }
        Invoke-LabCheck -Command 'CertManagement/CertGetExpired_Windows.ps1' -Test {
            $expired = @(Invoke-SnippetFile -Path 'CertManagement/CertGetExpired_Windows.ps1' -Parameters @{ StoreLocation = 'LocalMachine'; StoreName = $storeName })
            Assert-Lab -Condition ($expired.Count -eq 1 -and $expired[0].Thumbprint -eq $fixtures[-2]) -Message 'The expired fixture was not isolated correctly.'
        }
        Invoke-LabCheck -Command 'CertManagement/CertGetExpiring.ps1' -Test {
            $path = Join-Path $scratch 'expiring.csv'
            $soon = @(Invoke-SnippetFile -Path 'CertManagement/CertGetExpiring.ps1' -Parameters @{ StorePath = $storePath; WithinDays = 7; OutputPath = $path })
            $csv = @(Import-Csv -LiteralPath $path)
            Assert-Lab -Condition ($soon.Count -eq 1 -and $soon[0].Thumbprint -eq $fixtures[5]) -Message 'The seven-day window did not isolate the expiring certificate.'
            Assert-Lab -Condition ($csv.Count -eq 1 -and $csv[0].Thumbprint -eq $fixtures[5]) -Message 'The expiration CSV disagreed with the report.'
        }
        Invoke-LabCheck -Command 'CertManagement/CertSendList2Csv.ps1' -Test {
            $path = Join-Path $scratch 'inventory.csv'
            $file = Invoke-SnippetFile -Path 'CertManagement/CertSendList2Csv.ps1' -Parameters @{ StorePath = $storePath; OutputPath = $path }
            $actual = @(Import-Csv -LiteralPath $path | ForEach-Object Thumbprint | Sort-Object)
            $expected = @(Get-ChildItem -LiteralPath $storePath | ForEach-Object Thumbprint | Sort-Object)
            Assert-Lab -Condition ($file.FullName -eq $path -and $actual.Count -ge 2 -and ($actual -join ',') -eq ($expected -join ',')) -Message 'CSV inventory differed from the disposable store.'
        }
        Invoke-LabCheck -Command 'CertManagement/CertDeleteExpired_Windows.ps1' -Test {
            $preview = @(Invoke-SnippetFile -Path 'CertManagement/CertDeleteExpired_Windows.ps1' -Parameters @{ StorePath = $storePath })
            Assert-Lab -Condition ($preview.Count -eq 1 -and $preview[0].Thumbprint -eq $fixtures[-2] -and -not $preview[0].Deleted) -Message 'Refusing deletion after an unexpected preview.'
            $before = @(Get-ChildItem -LiteralPath $storePath | ForEach-Object Thumbprint)
            Assert-Lab -Condition ($fixtures[-2] -in $before -and $fixtures[5] -in $before) -Message 'The preview removed a certificate.'
            $deleted = @(Invoke-SnippetFile -Path 'CertManagement/CertDeleteExpired_Windows.ps1' -Parameters @{ StorePath = $storePath; Delete = $true })
            $after = @(Get-ChildItem -LiteralPath $storePath | ForEach-Object Thumbprint)
            Assert-Lab -Condition ($deleted.Count -eq 1 -and $deleted[0].Deleted -and $deleted[0].Thumbprint -eq $fixtures[-2]) -Message 'The expired fixture was not reported deleted.'
            Assert-Lab -Condition ($fixtures[-2] -notin $after -and $fixtures[5] -in $after -and $after.Count -eq $before.Count - 1) -Message 'The wrong certificate was removed.'
        }

        $caName = "Toolbox-$LabId-CA"
        $machineStore = 'Cert:\LocalMachine\My'
        $roots = @(Get-ChildItem -LiteralPath $machineStore | Where-Object { $_.HasPrivateKey -and $_.Subject -eq $_.Issuer -and $_.GetNameInfo('SimpleName', $false) -eq $caName })
        if ($roots.Count -eq 1 -and (Get-Service -Name CertSvc -ErrorAction SilentlyContinue).Status -eq 'Running') {
            Invoke-LabCheck -Command 'CertManagement/CertRequest.ps1' -Detail 'Requested a new Machine certificate for SRV01 with the default enrollment permissions.' -Test {
                $requestName = "srv01.$DomainName"
                $before = @(Get-ChildItem -LiteralPath $machineStore | ForEach-Object Thumbprint)
                $answer = Invoke-SnippetFile -Path 'CertManagement/CertRequest.ps1' -Parameters @{ Template = 'Machine'; DnsName = $requestName; CertStoreLocation = $machineStore }
                $thumb = $answer.Certificate.Thumbprint
                Assert-Lab -Condition ($answer.Status -eq 'Issued' -and $thumb -match '^[0-9A-F]{40}$' -and $thumb -notin $before) -Message 'The lab CA did not issue a new Machine certificate.'
                $leaf = Get-Item -LiteralPath "$machineStore\$thumb"
                Assert-Lab -Condition ($leaf.HasPrivateKey -and $leaf.Issuer -eq $roots[0].Subject -and $leaf.NotAfter -gt (Get-Date)) -Message 'The new certificate issuer, private key or lifetime was incorrect.'
                Assert-Lab -Condition ($leaf.GetNameInfo('DnsName', $false) -eq $requestName) -Message 'The certificate did not contain the requested name.'
            }
        }
        else {
            $path = 'CertManagement/CertRequest.ps1'
            Skip-LabCheck -Command $path -Reason 'The disposable enterprise CA was unavailable.'
        }
    }
    finally {
        # Remove only fixtures created by this invocation. The synthetic DHCP role and scopes leave with the lab.
        try {
            if ($fixtures.ZoneCreated) { Remove-DnsServerZone -ComputerName $dc -Name $zone -Force }
        }
        finally {
            try {
                if ($fixtures.StoreCreated) { Remove-Item -LiteralPath $storePath -Recurse -Force -Confirm:$false }
                if ($fixtures.Self) { Remove-Item -LiteralPath "$userStore\$($fixtures.Self.Thumbprint)" -DeleteKey -Force -Confirm:$false }
            }
            finally { Remove-Item -LiteralPath $scratch -Recurse -Force -Confirm:$false }
        }
    }
}
