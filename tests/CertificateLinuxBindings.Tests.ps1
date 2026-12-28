Describe 'Linux web server certificate references' {
    BeforeAll {
        . (Join-Path $PSScriptRoot .. AdminToolbox.ps1)
    }

    It 'finds literal nginx and Apache references without evaluating directives or matching keys and comments' {
        $nginx = (New-Item -ItemType Directory -Path "$TestDrive/nginx").FullName
        $apache = (New-Item -ItemType Directory -Path "$TestDrive/httpd/conf.d" -Force).Parent.FullName
        @'
    ssl_certificate "/example.test/site cert.pem"; # public chain
    ssl_certificate_key /example.test/private.key;
    # ssl_certificate /example.test/disabled.pem;
    include /example.test/*.conf;
'@ | Set-Content -LiteralPath "$nginx/nginx.conf"
        @'
    SSLCertificateFile /example.test/site.crt
    SSLCertificateChainFile '/example.test/chain file.pem'
    SSLCertificateKeyFile /example.test/private.key
'@ | Set-Content -LiteralPath "$apache/conf.d/ssl.conf"
        'ssl_certificate /example.test/wrong.pem;' | Set-Content -LiteralPath "$nginx/private.key"

        $rows = @(Get-LinuxCertificateBinding -ConfigurationDirectory $nginx, $apache, "$TestDrive/absent")
        $rows.Count | Should -Be 3
        $rows.Path | Should -Contain '/example.test/site cert.pem'
        $rows.Path | Should -Contain '/example.test/site.crt'
        $rows.Path | Should -Contain '/example.test/chain file.pem'
        $rows[0].Description | Should -Match 'nginx.*nginx\.conf'
        $rows[1].Description | Should -Match 'Apache.*ssl\.conf'
    }

    It 'reports incomplete checks separately and never guesses a dynamic or relative path' {
        $folder = (New-Item -ItemType Directory -Path "$TestDrive/partial").FullName
        @'
    ssl_certificate /example.test/$hostname.pem;
    ssl_certificate relative.crt;
    ssl_trusted_certificate /example.test/literal.pem;
'@ | Set-Content -LiteralPath "$folder/nginx.conf"
        $rows = @(Get-LinuxCertificateBinding $folder)
        $rows.Count | Should -Be 2
        $rows[0].Path | Should -BeExactly '/example.test/literal.pem'
        $rows[1].Path | Should -BeExactly ''
        $rows[1].Description | Should -Match 'could not be checked'
    }

    It 'skips oversized files even if they start with a valid directive' {
        $folder = (New-Item -ItemType Directory -Path "$TestDrive/oversize").FullName
        'SSLCertificateFile /example.test/site.crt', ('#' * 300KB) | Set-Content -LiteralPath "$folder/large.conf"
        $rows = @(Get-LinuxCertificateBinding $folder)
        $rows.Count | Should -Be 1
        $rows[0].Path | Should -BeExactly ''
    }

    It 'resolves enabled sites and certificate aliases but skips links to unrelated configuration files' -Skip:$IsWindows {
        $root = (New-Item -ItemType Directory -Path "$TestDrive/links").FullName
        $null = New-Item -ItemType Directory -Path "$root/sites-enabled", "$root/sites-available"
        $target = (New-Item -ItemType File -Path "$root/target.pem").FullName
        $null = New-Item -ItemType SymbolicLink -Path "$root/live.pem" -Target $target
        ('ssl_certificate "{0}/live.pem";' -f $root) | Set-Content -LiteralPath "$root/sites-available/default"
        $null = New-Item -ItemType SymbolicLink -Path "$root/sites-enabled/default" -Target "$root/sites-available/default"
        'ssl_certificate /example.test/other.pem;' | Set-Content -LiteralPath "$TestDrive/other.conf"
        $null = New-Item -ItemType SymbolicLink -Path "$root/sites-enabled/other.conf" -Target "$TestDrive/other.conf"

        $rows = @(Get-LinuxCertificateBinding $root)
        $rows.Count | Should -Be 2
        $rows[0].Path | Should -BeExactly $target
        $rows[0].Description | Should -Match 'sites-enabled/default'
        $rows[1].Path | Should -BeExactly ''
    }
}
