[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester test cases and mocks share variables from setup blocks.')]
param()

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')

    # Only disposable keys and certificates. No OS store, keychain, service or elevation is used.
    $key = [Security.Cryptography.ECDsa]::Create()
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
        'CN=test.invalid', $key, [Security.Cryptography.HashAlgorithmName]::SHA256
    )
    $now = [DateTimeOffset]::UtcNow
    $old = $request.CreateSelfSigned($now.AddDays(-30), $now.AddDays(-1))
    $current = $request.CreateSelfSigned($now.AddDays(-1), $now.AddDays(30))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($true, $false, 0, $true))
    $authority = $request.CreateSelfSigned($now.AddDays(-30), $now.AddDays(-2))
    try {
        $expiredPem = $old.ExportCertificatePem()
        $expiredDer = $old.RawData
        $thumbprint = $old.Thumbprint
        $validPem = $current.ExportCertificatePem()
        $rootPem = $authority.ExportCertificatePem()
        $privateKeyPem = $key.ExportPkcs8PrivateKeyPem()
    }
    finally {
        $old.Dispose()
        $current.Dispose()
        $authority.Dispose()
        $key.Dispose()
    }

    function Test-ToolboxAdministrator { $false }
    function Test-ToolboxSystemStore { $false }
    function Invoke-ToolboxElevated { throw 'Unexpected elevation.' }
    function Get-LinuxCertificateBinding {}
    function Invoke-UnixTool { throw 'Unexpected native command.' }
}

Describe 'Certificate files and guided cleanup' {
    BeforeAll {
        # Exercise the Linux file path on other platforms using only TestDrive.
        function Get-CertificateStorageType { 'File' }
    }

    BeforeEach {
        $base = (Get-Item -LiteralPath $TestDrive).FullName
        if ($IsMacOS) { $base = $base -replace '^/var/', '/private/var/' }
        $scan = (New-Item -ItemType Directory -Path "$base/$([guid]::NewGuid())").FullName
        $backup = "$base/backup-$([guid]::NewGuid())"
    }

    It 'rejects a non-filesystem backup location before scanning' {
        { Get-CertificateRemovalPlan -Path $scan -BackupFolder 'Env:HOME' } | Should -Throw '*filesystem*'
    }

    It 'keeps path-only calls read-only and deletes only a reviewed copy, with a restorable backup' {
        $expiredPem | Set-Content -LiteralPath "$scan/one.pem"
        $expiredPem | Set-Content -LiteralPath "$scan/two.pem"
        $validPem | Set-Content -LiteralPath "$scan/current.crt"
        $before = (Get-FileHash -LiteralPath "$scan/one.pem").Hash
        $rows = @(Remove-ExpiredCertificate -Path $scan -BackupFolder $backup -WarningAction SilentlyContinue)
        $rows.Count | Should -Be 2
        $rows[0].SelectionId | Should -Not -Be $rows[1].SelectionId
        $rows[0].PSObject.Properties.Name | Should -Not -Contain Bytes
        $backup | Should -Not -Exist
        "$scan/one.pem" | Should -Exist
        $plan = Get-ToolboxRunPlan Remove-ExpiredCertificate @{ Path = $scan; BackupFolder = $backup }
        $final = Complete-CertificateRemovalPlan -Plan $plan -Number 1
        $final.Summary | Should -Match 'one.pem'
        $final.Summary | Should -Not -Match 'two.pem'
        $argument = $final.Argument
        $argument.Path.Count | Should -Be 1
        $argument.SelectionId | Should -Be @($rows[0].SelectionId)
        $expiredPem | Set-Content -LiteralPath "$scan/added.crt"
        $deleted = Remove-ExpiredCertificate @argument
        $deleted.Result | Should -Be 'Deleted'
        "$scan/one.pem" | Should -Not -Exist
        foreach ($file in 'two.pem','current.crt','added.crt') { "$scan/$file" | Should -Exist }
        (Get-FileHash -LiteralPath $deleted.Backup).Hash | Should -Be $before
        $record = Get-Content -Raw -LiteralPath (Join-Path (Split-Path $deleted.Backup) 'restore.json') | ConvertFrom-Json
        $record.Location | Should -Be $deleted.Location
        $record.Thumbprint | Should -Be $thumbprint
        $record.SHA256 | Should -Be $before
        Copy-Item -LiteralPath $deleted.Backup -Destination $record.Location
        (Get-FileHash -LiteralPath $record.Location).Hash | Should -Be $before
    }

    It 'keeps inventory link support but never removes link targets or follows a linked folder' -Skip:$IsWindows {
        $outside = (New-Item -ItemType Directory -Path "$base/outside").FullName
        $target = "$outside/expired.crt"
        $expiredPem | Set-Content -LiteralPath $target
        $null = New-Item -ItemType SymbolicLink -Path "$scan/first.pem" -Target $target
        $null = New-Item -ItemType SymbolicLink -Path "$scan/chain.pem" -Target "$scan/first.pem"
        $null = New-Item -ItemType SymbolicLink -Path "$scan/sub" -Target $outside
        @(Get-CertificateReport -Status Expired -Path $scan).Count | Should -Be 1
        @(Remove-ExpiredCertificate -Path $scan).Count | Should -Be 0
        { Get-CertificateRemovalPlan -Path "$scan/sub/expired.crt" } | Should -Throw '*links*'
        $target | Should -Exist
    }

    It 'keeps paths differing only by case distinct' -Skip:(-not $IsLinux) {
        foreach ($file in 'Case.cer','case.cer') { [IO.File]::WriteAllBytes("$scan/$file", $expiredDer) }
        $plan = Get-CertificateRemovalPlan -Path $scan -BackupFolder $backup
        $plan.Candidates.Count | Should -Be 2
        $argument = (Complete-CertificateRemovalPlan -Plan $plan -Number 1,2).Argument
        $argument.Path.Count | Should -Be 2
        @(Remove-ExpiredCertificate @argument).Count | Should -Be 2
    }

    It 'protects authorities, mixed files, known service references and possible private keys' {
        $validPem | Set-Content -LiteralPath "$scan/valid.pem"
        $expiredPem, $validPem | Set-Content -LiteralPath "$scan/bundle.pem"
        $expiredPem, $privateKeyPem | Set-Content -LiteralPath "$scan/with-key.pem"
        $rootPem | Set-Content -LiteralPath "$scan/authority.crt"
        $expiredPem | Set-Content -LiteralPath "$scan/site.crt"
        $expiredPem | Set-Content -LiteralPath "$scan/paired.pem"
        'placeholder' | Set-Content -LiteralPath "$scan/paired.key"
        $before = Get-ChildItem -LiteralPath $scan -File | Get-FileHash
        function Get-LinuxCertificateBinding {
            [pscustomobject]@{ Path = [IO.Path]::Combine($scan, 'site.crt'); Description = 'nginx ssl_certificate' }
        }
        $plan = Get-CertificateRemovalPlan -Path $scan
        $plan.Candidates.Count | Should -Be 5
        $plan.Candidates.CanDelete | Should -Not -Contain $true
        $plan.Candidates.PrivateKey | Should -Contain 'Yes'
        $reasons = $plan.Candidates.Status -join ' '
        foreach ($word in 'authority','other data','nginx','private key','matching .key') { $reasons | Should -Match $word }
        { Complete-CertificateRemovalPlan -Plan $plan -Number 1 } | Should -Throw '*protected*'
        foreach ($file in $before) { (Get-FileHash -LiteralPath $file.Path).Hash | Should -Be $file.Hash }
    }

    It 'rejects stale bytes, even with the same certificate, before backing up or deleting anything' {
        $expiredPem | Set-Content -LiteralPath "$scan/old.pem"
        $plan = Get-CertificateRemovalPlan -Path $scan -BackupFolder $backup
        $argument = (Complete-CertificateRemovalPlan $plan 1).Argument
        '' | Add-Content -LiteralPath "$scan/old.pem"
        { Remove-ExpiredCertificate @argument } | Should -Throw '*changed*'
        "$scan/old.pem" | Should -Exist
        $backup | Should -Not -Exist
    }

    It 'keeps the entire selection when a backup fails verification' {
        foreach ($file in 'first.cer','second.cer') { [IO.File]::WriteAllBytes("$scan/$file", $expiredDer) }
        $plan = Get-CertificateRemovalPlan -Path $scan -BackupFolder $backup
        $argument = (Complete-CertificateRemovalPlan $plan 1,2).Argument
        $failFile = "$($argument.SelectionId[1]).bak"
        Mock Get-FileHash { [pscustomobject]@{ Hash = 'wrong' } } -ParameterFilter { "$LiteralPath" -like "*$failFile" }
        { Remove-ExpiredCertificate @argument } | Should -Throw '*verify*'
        "$scan/first.cer" | Should -Exist
        "$scan/second.cer" | Should -Exist
    }

    It 'selects only the eligible certificates from the displayed scan when given All' {
        foreach ($file in 'first.pem','protected.pem','third.pem') { $expiredPem | Set-Content -LiteralPath "$scan/$file" }
        'placeholder' | Set-Content -LiteralPath "$scan/protected.key"
        $plan = Get-CertificateRemovalPlan -Path $scan -BackupFolder $backup
        $plan.Candidates.CanDelete | Should -Be @($true, $false, $true)
        $expiredPem | Set-Content -LiteralPath "$scan/added.pem"
        Mock Write-Host {}
        function Read-ToolboxLine {
            param($Prompt)
            $Prompt | Should -Match 'All \(2 eligible\)'
            'aLl'
        }
        $final = Read-CertificateSelection -Plan $plan
        $final.Argument.SelectionId | Should -Be $plan.Candidates[0,2].SelectionId
        $final.Summary | Should -Match 'Selected for deletion \(2\)'
        $final.Summary | Should -Not -Match 'protected.pem|added.pem'
        $backup | Should -Not -Exist
        $argument = $final.Argument
        $deleted = @(Remove-ExpiredCertificate @argument)
        $deleted.Count | Should -Be 2
        foreach ($row in $deleted) { $row.Backup | Should -Exist }
        foreach ($file in 'first.pem','third.pem') { "$scan/$file" | Should -Not -Exist }
        foreach ($file in 'protected.pem','added.pem') { "$scan/$file" | Should -Exist }
    }

    It 'offers no selection when every certificate is protected or the scan is empty' {
        Mock Write-Host {}
        Mock Read-ToolboxLine { 'All' }
        Read-CertificateSelection (Get-CertificateRemovalPlan -Path $scan) | Should -BeNullOrEmpty
        $rootPem | Set-Content -LiteralPath "$scan/authority.crt"
        Read-CertificateSelection (Get-CertificateRemovalPlan -Path $scan) | Should -BeNullOrEmpty
        Should -Invoke Read-ToolboxLine -Exactly -Times 2 -ParameterFilter { $Prompt -like '*Press Enter to go back*' }
    }

    It 'allows cancellation, rejects mixed selections and requires RUN even after All' {
        $expiredPem | Set-Content -LiteralPath "$scan/old.pem"
        function Get-CertificateCleanupPath { $scan }
        $script:answers = [Collections.Generic.Queue[string]]::new()
        function Read-ToolboxLine {
            if (-not $script:answers.Count) { throw 'Unexpected prompt.' }
            $script:answers.Dequeue()
        }
        Mock Write-Host {}
        Mock Show-ToolboxResult {}
        Mock Write-ToolboxHeader {}
        $tool = Get-ToolboxTool | Where-Object Command -EQ Remove-ExpiredCertificate
        $fields = Get-ToolboxParameter Remove-ExpiredCertificate
        $fields.Name | Should -Be @('Path','BackupFolder')
        $fields[0].Mandatory | Should -BeFalse
        $fields[0].Default | Should -Be @($scan)
        (Get-Command Remove-ExpiredCertificate).Parameters.Path.Attributes.Mandatory | Should -Contain $true
        foreach ($attempt in @(
            @('', $backup, ''),
            @('', $backup, '0', '1,1', 'All,1', '1', 'run', ''),
            @('', $backup, 'all', '', '')
        )) {
            foreach ($answer in $attempt) { $script:answers.Enqueue($answer) }
            Invoke-ToolboxMenuTool $tool
            $script:answers.Count | Should -Be 0
            "$scan/old.pem" | Should -Exist
            $backup | Should -Not -Exist
        }
        foreach ($answer in '', $backup, '1', 'RUN', '') { $script:answers.Enqueue($answer) }
        Invoke-ToolboxMenuTool $tool
        $script:answers.Count | Should -Be 0
        "$scan/old.pem" | Should -Not -Exist
        Should -Invoke Show-ToolboxResult -Exactly -Times 1
    }
}

Describe 'macOS certificate review' {
    BeforeAll {
        function Get-CertificateStorageType { 'Keychain' }
        function Invoke-UnixTool {
            param($FileName, $ArgumentList)
            if ($FileName -ne '/usr/bin/security' -or $ArgumentList[-1] -ne $chain) { throw 'Unexpected keychain.' }
            switch ($ArgumentList[0]) {
                'find-certificate' { $expiredPem }
                'find-identity' {
                    if ('-v' -in $ArgumentList) { throw 'Expired identities were excluded.' }
                    $identityOutput
                }
                'delete-certificate' { $script:deletes.Add(($ArgumentList -join ' ')) }
                default { throw 'Unexpected command.' }
            }
        }
    }

    BeforeEach {
        $script:deletes = [Collections.Generic.List[string]]::new()
        $chain = (New-Item -ItemType File -Path "$TestDrive/$([guid]::NewGuid()).keychain-db").FullName
        if ($IsMacOS) { $chain = $chain -replace '^/var/', '/private/var/' }
        $identityOutput = '    0 identities found'
    }

    It 'suggests only the login keychain and protects expired identities or incomplete identity checks' {
        $default = @(Get-CertificateCleanupPath)
        $default.Count | Should -Be 1
        $default[0] | Should -Match 'login.keychain-db$'
        $identityOutput = "  1) $thumbprint `"old`" (CSSMERR_TP_CERT_EXPIRED)", '   1 identities found', '   0 valid identities found'
        $plan = Get-CertificateRemovalPlan -Path $chain
        $plan.Candidates[0].PrivateKey | Should -Be 'Yes'
        $plan.Candidates[0].CanDelete | Should -BeFalse
        $identityOutput = '1 identities found'
        $plan = Get-CertificateRemovalPlan -Path $chain
        $plan.Candidates[0].PrivateKey | Should -Be 'Unknown'
        $plan.Candidates[0].CanDelete | Should -BeFalse
        $script:deletes.Count | Should -Be 0
    }

    It 'backs up the public certificate and targets only its exact hash and keychain' {
        $plan = Get-CertificateRemovalPlan -Path $chain -BackupFolder $TestDrive
        $argument = (Complete-CertificateRemovalPlan $plan 1).Argument
        $result = Remove-ExpiredCertificate @argument
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($expiredDer))
        $script:deletes | Should -Be @("delete-certificate -Z $hash $chain")
        (Get-FileHash -LiteralPath $result.Backup).Hash | Should -Be $hash
    }
}
