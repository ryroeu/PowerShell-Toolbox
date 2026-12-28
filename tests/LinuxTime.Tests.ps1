BeforeAll {
    . (Join-Path $PSScriptRoot .. AdminToolbox.ps1)
}

Describe 'Linux time services' {
    BeforeAll {
        # Keep the daemon and the privileged configuration paths out of every test.
        function Get-LinuxTimePath { $script:configPath }
        function Invoke-UnixTool {
            param($FileName, $ArgumentList)
            $operation = "$FileName $($ArgumentList -join ' ')"
            $script:operations.Add($operation)
            switch -Wildcard ($operation) {
                'systemctl list-units *' { $script:units }
                'systemctl restart *' {
                    if ($script:failRestart) { $script:failRestart = $false; throw 'Service restart failed' }
                }
                'timedatectl show-timesync' { $script:timeSettings }
                'timedatectl show-timesync --property=NTPMessage --value' { $script:message }
                'timedatectl show --property=NTPSynchronized --value' { 'no' }
                'chronyc -N -c sources -a' {
                    if ($script:starting) { $script:starting = $false; '^,?,?,0,0,0,0,0,0,0' }
                    else { $script:sources }
                }
                'chronyc -n tracking' { 'Last offset : +0.000123 seconds' }
                'chronyc burst 1/1' { '200 OK' }
                'chronyd -p -f *' {
                    Get-Content -LiteralPath $ArgumentList[2] | Where-Object { $_ -notmatch '^#' }
                    $script:included
                }
                'cp *' { [IO.File]::Copy($ArgumentList[2], $ArgumentList[3]) }
                default { throw "Unexpected invocation of $operation" }
            }
        }
    }

    BeforeEach {
        Mock Start-Sleep {}
        $script:message = ''
        $script:operations = [Collections.Generic.List[string]]::new()
        $script:units = 'systemd-timesyncd.service loaded active running Network Time Synchronization'
        $script:configPath = Join-Path $TestDrive "$([guid]::NewGuid()).conf"
        $script:timeSettings = 'SystemNTPServers=time.nist.gov', 'FallbackNTPServers=fallback.test', 'ServerName=time.nist.gov'
        $script:sources = '^,*,clock.test,1,6,377,33,0,0,0', '^,+,pool.test,2,6,377,11,0,0,0', '^,-,pool.test,2,6,377,12,0,0,0'
        $script:included = $null
        $script:failRestart = $false
        $script:starting = $false
    }

    It 'reports the configured and current timesyncd sources without claiming a fresh sync' {
        $result = Sync-LinuxComputerTime
        $result.Source | Should -Be 'time.nist.gov'
        $result.Servers | Should -Be 'time.nist.gov'
        $result.Status | Should -Match 'no$'
        $result.SyncResult | Should -Match 'Requested'
        $script:operations | Should -Contain 'systemctl restart systemd-timesyncd'
        Test-Path -LiteralPath $script:configPath | Should -BeFalse
    }

    It 'uses a timesyncd drop-in, clears prior lists and respects the NIST poll interval' {
        $null = Set-LinuxTimeSource -TimeServer time.nist.gov
        $text = Get-Content -LiteralPath $script:configPath -Raw
        $text | Should -Match "NTP=`nNTP=time.nist.gov`nPollIntervalMinSec=256"
        $script:timeSettings = 'SystemNTPServers=first.test 2001:db8::1'
        $updated = Set-LinuxTimeSource -TimeServer first.test, '2001:db8::1'
        $updated.Servers | Should -Be 'first.test, 2001:db8::1'
        Get-Content -LiteralPath $script:configPath -Raw | Should -Not -Match 'nist|PollIntervalMinSec'
    }

    It 'reports only an accepted response from the restarted daemon as fresh' {
        $script:message = '{ Ignored=yes, PacketCount=1 }'
        (Sync-LinuxComputerTime).SyncResult | Should -Match 'Requested'
        $script:message = '{ Ignored=no, PacketCount=1 }'
        (Sync-LinuxComputerTime).SyncResult | Should -Match 'accepted'
    }

    It 'keeps unmanaged files and competing network settings intact' {
        $script:timeSettings = 'LinkNTPServers=dhcp.test'
        { Set-LinuxTimeSource -TimeServer time.nist.gov } | Should -Throw '*Network or runtime*'
        'manual' | Set-Content -LiteralPath $script:configPath
        { Set-LinuxTimeSource -TimeServer time.nist.gov } | Should -Throw '*unmanaged*'
        Get-Content -LiteralPath $script:configPath | Should -Be 'manual'
        $script:operations -match 'restart' | Should -BeNullOrEmpty
    }

    It 'removes a new drop-in when a later override wins' {
        { Set-LinuxTimeSource -TimeServer other.test } | Should -Throw '*did not load*'
        Test-Path -LiteralPath $script:configPath | Should -BeFalse
        ($script:operations -match 'restart').Count | Should -Be 2
    }

    It 'requests one chrony measurement and identifies the selected source' {
        $script:units = 'chrony.service loaded active running chrony'
        $result = Sync-LinuxComputerTime
        $result.Service | Should -Be 'chrony'
        $result.Source | Should -Be 'clock.test'
        $result.Servers | Should -Be 'clock.test, pool.test'
        $result.SyncResult | Should -Match 'Requested'
        $script:operations | Should -Contain 'chronyc burst 1/1'
        $script:operations -match 'makestep|restart' | Should -BeNullOrEmpty
    }

    It 'replaces ordinary chrony sources without accumulating entries or discarding other settings' {
        $script:units = 'chronyd.service loaded active running chronyd'
        'pool old.test iburst', 'driftfile /var/lib/chrony/drift' | Set-Content -LiteralPath $script:configPath
        $script:sources = '^,?,time.nist.gov,0,8,0,0,0,0,0'
        $null = Set-LinuxTimeSource -TimeServer time.nist.gov
        Get-Content -LiteralPath $script:configPath | Should -Contain 'server time.nist.gov minpoll 8'
        $script:sources = '^,+,pool.test,2,6,377,11,0,0,0', '^,*,clock.test,1,6,377,33,0,0,0'
        $null = Set-LinuxTimeSource -TimeServer clock.test, pool.test
        $text = Get-Content -LiteralPath $script:configPath
        $text | Should -Contain 'driftfile /var/lib/chrony/drift'
        $text | Should -Contain '# Previous source: pool old.test iburst'
        $text -match '^server ' | Should -Be @('server clock.test', 'server pool.test')
        $script:operations | Should -Contain 'systemctl restart chronyd'
    }

    It 'restores the original chrony configuration after a failed restart' {
        $script:units = 'chrony.service loaded active running chrony'
        $script:failRestart = $true
        'pool old.test iburst' | Set-Content -LiteralPath $script:configPath
        { Set-LinuxTimeSource -TimeServer clock.test } | Should -Throw '*restart failed*'
        Get-Content -LiteralPath $script:configPath | Should -Be 'pool old.test iburst'
        ($script:operations -match '^systemctl restart chrony$').Count | Should -Be 2
    }

    It 'allows chrony to finish loading names before verifying the new settings' {
        $script:units = 'chrony.service loaded active running chrony'
        $script:starting = $true
        'server old.test' | Set-Content -LiteralPath $script:configPath
        $row = Set-LinuxTimeSource -TimeServer clock.test,pool.test
        $row.Source | Should -Be 'clock.test'
        ($script:operations -match '^systemctl restart').Count | Should -Be 1
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'rejects additional or authenticated sources before changing chrony settings' {
        $script:units = 'chrony.service loaded active running chrony'
        $script:included = 'server from-include.test'
        'server old.test' | Set-Content -LiteralPath $script:configPath
        { Set-LinuxTimeSource -TimeServer clock.test } | Should -Throw '*other sources*'
        Get-Content -LiteralPath $script:configPath | Should -Be 'server old.test'
        $script:included = $null
        'server secure.test iburst nts' | Set-Content -LiteralPath $script:configPath
        { Set-LinuxTimeSource -TimeServer clock.test } | Should -Throw '*authentication*'
        $script:operations -match 'restart' | Should -BeNullOrEmpty
    }

    It 'preserves additional files loaded by a chrony sourcedir' {
        $script:units = 'chrony.service loaded active running chrony'
        $directory = New-Item -ItemType Directory -Path (Join-Path $TestDrive sources)
        "sourcedir $($directory.FullName)" | Set-Content -LiteralPath $script:configPath
        'pool managed.test iburst' | Set-Content -LiteralPath (Join-Path $directory.FullName managed.sources)
        { Set-LinuxTimeSource -TimeServer clock.test } | Should -Throw '*also loads sources*'
        $script:operations -match 'restart' | Should -BeNullOrEmpty
    }

    It 'does not guess between multiple or unsupported active services' {
        $script:units = $script:units, 'chrony.service loaded active running chrony'
        { Sync-LinuxComputerTime } | Should -Throw '*one active*'
        $script:units = 'ntpd.service loaded active running ntpd'
        { Set-LinuxTimeSource -TimeServer clock.test } | Should -Throw '*one active*'
        $script:operations -match 'restart|burst' | Should -BeNullOrEmpty
    }
}
