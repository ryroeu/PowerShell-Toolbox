Describe 'Linux certificate cleanup' -Skip:(-not $IsLinux) {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
        $ConfirmPreference = 'None'

        # Generate disposable certificates locally. No system trust store or external tool is involved.
        $key = [Security.Cryptography.ECDsa]::Create()
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            'CN=test.invalid', $key, [Security.Cryptography.HashAlgorithmName]::SHA256
        )
        $now = [DateTimeOffset]::UtcNow
        $old = $request.CreateSelfSigned($now.AddDays(-30), $now.AddDays(-1))
        $current = $request.CreateSelfSigned($now.AddDays(-1), $now.AddDays(30))
        try {
            $expiredPem = $old.ExportCertificatePem()
            $expiredDer = $old.RawData
            $validPem = $current.ExportCertificatePem()
            $privateKeyPem = $key.ExportPkcs8PrivateKeyPem()
        }
        finally {
            $old.Dispose()
            $current.Dispose()
            $key.Dispose()
        }
    }

    It 'deletes each expired target once even when several links point outside the scanned folder' {
        $scan = (New-Item -ItemType Directory -Path "$TestDrive/scan").FullName
        $outside = (New-Item -ItemType Directory -Path "$TestDrive/outside").FullName
        $target = "$outside/expired.crt"
        $expiredPem | Set-Content -LiteralPath $target
        $null = New-Item -ItemType SymbolicLink -Path "$scan/first.pem" -Target $target
        $null = New-Item -ItemType SymbolicLink -Path "$scan/second.pem" -Target $target
        $null = New-Item -ItemType SymbolicLink -Path "$scan/chain.pem" -Target "$scan/first.pem"

        $rows = @(Remove-ExpiredCertificate -Path $scan)
        $rows.Count | Should -Be 1
        $rows[0].Location | Should -BeExactly $target
        $rows[0].Result | Should -Be 'Deleted'
        $target | Should -Not -Exist
    }

    It 'keeps distinct target paths that differ only by case separate' {
        $scan = (New-Item -ItemType Directory -Path "$TestDrive/aliases").FullName
        $upper = "$TestDrive/Case.cer"
        $lower = "$TestDrive/case.cer"
        [IO.File]::WriteAllBytes($upper, $expiredDer)
        [IO.File]::WriteAllBytes($lower, $expiredDer)
        $null = New-Item -ItemType SymbolicLink -Path "$scan/one.cer" -Target $upper
        $null = New-Item -ItemType SymbolicLink -Path "$scan/two.cer" -Target $lower

        $rows = @(Remove-ExpiredCertificate -Path $scan)
        $rows.Count | Should -Be 2
        $rows.Location -ccontains $upper | Should -BeTrue
        $rows.Location -ccontains $lower | Should -BeTrue
        $upper | Should -Not -Exist
        $lower | Should -Not -Exist
    }

    It 'leaves valid certificates, bundles and certificates with a private key byte-for-byte unchanged' {
        $scan = (New-Item -ItemType Directory -Path "$TestDrive/mixed").FullName
        $validPem | Set-Content -LiteralPath "$scan/valid.pem"
        $expiredPem, $validPem | Set-Content -LiteralPath "$scan/bundle.pem"
        $expiredPem, $privateKeyPem | Set-Content -LiteralPath "$scan/with-key.pem"
        $before = Get-ChildItem -LiteralPath $scan -File | Get-FileHash

        $rows = @(Remove-ExpiredCertificate -Path $scan)
        $rows.Count | Should -Be 2
        $rows.Location | Should -Not -Contain "$scan/valid.pem"
        foreach ($row in $rows) { $row.Result | Should -Match '^Kept' }
        foreach ($file in $before) { (Get-FileHash -LiteralPath $file.Path).Hash | Should -Be $file.Hash }
    }
}
