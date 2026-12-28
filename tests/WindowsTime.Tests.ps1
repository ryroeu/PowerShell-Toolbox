[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'The test-scoped Windows commands never touch the machine clock, registry or services.')]
param()

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
}

Describe 'Windows time service' {
    BeforeAll {
        function Get-CimInstance { $script:system }
        function Get-ADDomain { $script:domain }
        function Get-Service { @{ Status = $script:state } }
        function Start-Service { $script:calls.Add('start'); $script:state = 'Running' }
        function Restart-Service { $script:calls.Add('restart') }
        function Invoke-NativeTool {
            param($FileName, [string[]]$ArgumentList)
            $script:calls.Add("$FileName $($ArgumentList -join ' ')")
            switch ($ArgumentList[-1]) {
                '/status' { 'First line'; 'Second line' }
                '/source' { 'current.example.org,0x8 ' }
                '/resync' {
                    if ($script:failSync) { throw 'No time data was available.' }
                    'Resync completed.'
                }
            }
        }
    }

    BeforeEach {
        $script:calls = [Collections.Generic.List[string]]::new()
        $script:state = 'Running'
        $script:failSync = $false
        $script:system = @{ PartOfDomain = $false; DomainRole = 0 }
        $script:domain = @{ DNSRoot = 'example.org'; Forest = 'example.org'; PDCEmulator = 'dc.example.org' }
        $script:policy = @{}
        Mock Test-Path { $LiteralPath -like '*\Parameters' } -ParameterFilter { $LiteralPath -like 'HKLM:\SOFTWARE\Policies\Microsoft\W32Time\*' }
        Mock Get-ItemProperty {
            if ($LiteralPath -like '*\Policies\*') { return $script:policy }
            @{ Type = 'NTP'; NtpServer = 'one.example.org,0x8 two.example.org,0x8' }
        } -ParameterFilter { $LiteralPath -like 'HKLM:\*\W32Time\*' }
    }

    It 'distinguishes configured peers from the active source without parsing localized status labels' {
        $row = Get-WindowsTimeSource
        $row.Mode | Should -Be 'Fixed servers'
        $row.Servers | Should -Be 'one.example.org, two.example.org'
        $row.Source | Should -Be 'current.example.org'
        $row.Status | Should -Be "First line$([Environment]::NewLine)Second line"
    }

    It 'does not start a stopped service for a read' {
        $script:state = 'Stopped'
        $row = Get-WindowsTimeSource
        $row.Service | Should -Be 'Stopped'
        $row.Source | Should -BeNullOrEmpty
        $script:calls.Count | Should -Be 0
    }

    It 'starts Windows Time for a sync and preserves the domain configuration' {
        $script:state = 'Stopped'
        $script:system = @{ PartOfDomain = $true; DomainRole = 1 }
        $script:policy = @{ Type = 'NT5DS' }
        $row = Sync-WindowsComputerTime
        $row.Mode | Should -Be 'Domain'
        $row.SyncResult | Should -Be 'Resync completed.'
        $script:calls | Should -Be @('start', 'w32tm.exe /resync', 'w32tm.exe /query /source', 'w32tm.exe /query /status')
    }

    It 'uses client mode for every peer and requests a fresh measurement after restart' {
        $null = Set-WindowsTimeSource -TimeServer one.example.org, two.example.org
        $script:calls[0] | Should -Be 'w32tm.exe /config /manualpeerlist:one.example.org,0x8 two.example.org,0x8 /syncfromflags:manual /update'
        $script:calls[1..2] | Should -Be @('restart', 'w32tm.exe /resync')
    }

    It 'refuses a change on domain members, unverified hosts and inappropriate reliable sources' {
        { Set-WindowsTimeSource time.example.org -Reliable } | Should -Throw '*forest root*'
        $script:system = @{ PartOfDomain = $true; DomainRole = 3 }
        { Set-WindowsTimeSource time.example.org } | Should -Throw '*domain time*'
        { Set-WindowsTimeSource time.example.org -Reliable } | Should -Throw '*domain time*'
        $script:system = @{}
        { Set-WindowsTimeSource time.example.org } | Should -Throw '*verify domain*'
        $script:calls.Count | Should -Be 0
    }

    It 'permits only an explicitly selected and verified forest root PDC in a domain' {
        $script:system = @{ PartOfDomain = $true; DomainRole = 5; DNSHostName = 'dc'; Domain = 'example.org' }
        { Set-WindowsTimeSource time.example.org } | Should -Throw '*Reliable*'
        $script:domain.Forest = 'other.example.org'
        { Set-WindowsTimeSource time.example.org -Reliable } | Should -Throw '*forest root*'
        $script:calls.Count | Should -Be 0
        $script:domain.Forest = 'example.org'
        $null = Set-WindowsTimeSource time.example.org -Reliable
        $script:calls[0] | Should -Match '/reliable:yes'
    }

    It 'reads and protects group policy servers' {
        $script:policy = @{ NtpServer = 'managed.example.org,0x9' }
        { Set-WindowsTimeSource time.example.org } | Should -Throw '*Group Policy*'
        $script:calls.Count | Should -Be 0
        (Get-WindowsTimeSource).Servers | Should -Be 'managed.example.org'
    }

    It 'reports an unsuccessful first sync separately and fails an explicit sync' {
        $script:failSync = $true
        $row = Set-WindowsTimeSource time.example.org 3>&1
        $row[0].Message | Should -Match 'servers are saved.*No time data'
        $row[1].Service | Should -Be 'Running'
        { Sync-WindowsComputerTime } | Should -Throw '*No time data*'
    }
}
