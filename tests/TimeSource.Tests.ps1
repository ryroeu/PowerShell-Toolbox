BeforeAll {
    . (Join-Path $PSScriptRoot .. AdminToolbox.ps1)
}

Describe 'Time source commands and menu' {
    BeforeEach {
        $script:answers = [Collections.Generic.Queue[string]]::new()
        Mock Write-Host {}
        Mock Read-ToolboxLine { $script:answers.Dequeue() }
        Mock Test-ToolboxAdministrator { $true }
        Mock Set-WindowsTimeSource { $TimeServer }
        Mock Set-LinuxTimeSource { $TimeServer }
        Mock Set-MacTimeSource { $TimeServer }
        Mock Sync-WindowsComputerTime { 'Windows' }
        Mock Sync-LinuxComputerTime { 'Linux' }
        Mock Sync-MacComputerTime { 'MacOS' }
    }

    It 'exposes the three tools with the appropriate platform and permission flags' {
        foreach ($name in 'Get-TimeSource', 'Set-TimeSource', 'Sync-ComputerTime') {
            $entry = $script:ToolboxCatalog | Where-Object Command -EQ $name
            $entry.Platform | Should -Be @('Windows', 'Linux', 'MacOS')
            [bool]$entry.Admin | Should -Be ($name -ne 'Get-TimeSource')
            if ($entry.Admin) { $entry.Risk | Should -Be 'Change' }
        }
        $fields = Get-ToolboxParameter Set-TimeSource
        ($fields.Name -contains 'Reliable') | Should -Be $IsWindows
        ($fields | Where-Object Name -EQ Location).Choices | Should -Be (@($script:TimeSources.Keys) + 'Custom')
    }

    It 'resolves a valid selection for each region without mixing locations' {
        foreach ($region in $script:TimeSources.Keys) {
            foreach ($provider in $script:TimeSources[$region].Keys) {
                $configured = @(Set-TimeSource -Location $region -Provider $provider)
                $expected = @($script:TimeSources[$region][$provider])
                if ($IsMacOS) { $expected = @($expected[0]) }
                $configured | Should -Be $expected
            }
        }
        { Set-TimeSource -Location Asia -Provider 'Germany (PTB)' } | Should -Throw '*provider for Asia*'
        { Set-TimeSource -Location Europe -TimeServer 'clock.test' } | Should -Throw '*Custom*'
        { Set-TimeSource -Provider 'Japan (NICT)' } | Should -Throw '*location*'
    }

    It 'asks for region then provider, retries an invalid provider and previews the selected servers' {
        foreach ($answer in '1','3','1','n') { $script:answers.Enqueue($answer) }
        $argsForTool = Read-ToolboxArgument @{ Command = 'Set-TimeSource' }
        $argsForTool.Provider | Should -Be 'United States (NIST)'
        $argsForTool.Contains('TimeServer') | Should -BeFalse
        (Get-ToolboxRunPlan Set-TimeSource $argsForTool).Summary | Should -Match 'time\.nist\.gov'
        Set-TimeSource @argsForTool | Should -Be 'time.nist.gov'
    }

    It 'prompts on a direct call, allows a supplied location, and supports cancellation' {
        foreach ($answer in '2','cancel','1','n') { $script:answers.Enqueue($answer) }
        Set-TimeSource | Should -BeNullOrEmpty
        Should -Invoke Set-MacTimeSource -Times 0
        Should -Invoke Set-WindowsTimeSource -Times 0
        Should -Invoke Set-LinuxTimeSource -Times 0
        Set-TimeSource -Location 'North America' | Should -Be 'time.nist.gov'
    }

    It 'accepts custom addresses directly, positionally or via the location menu' {
        foreach ($answer in '7','2001:db8::1','n') { $script:answers.Enqueue($answer) }
        Set-TimeSource | Should -Be '2001:db8::1'
        Set-TimeSource '192.0.2.3' | Should -Be '192.0.2.3'
        Set-TimeSource -TimeServer 'clock.example.org' | Should -Be 'clock.example.org'
        if ($IsMacOS) { { Set-TimeSource -TimeServer a.test,b.test } | Should -Throw '*one network time server*' }
        else { Set-TimeSource -TimeServer a.test,b.test | Should -Be @('a.test','b.test') }
    }

    It 'rejects invalid servers before configuration or confirmation' {
        foreach ($invalid in '-sS', 'x/evil', 'server iburst', "ok.test`n", "ok.test`nserver bad.test", 'bad..test', '999.0.2.1', '123.4', 'clock:123') {
            { Set-TimeSource -TimeServer $invalid } | Should -Throw '*DNS name*'
            { Get-ToolboxRunPlan Set-TimeSource @{ TimeServer = $invalid } } | Should -Throw '*DNS name*'
        }
        Should -Invoke Set-MacTimeSource -Times 0
        Should -Invoke Set-WindowsTimeSource -Times 0
        Should -Invoke Set-LinuxTimeSource -Times 0
    }

    It 'requests elevation once per direct time change and forwards the original arguments' {
        Mock Test-ToolboxAdministrator { $false }
        Mock Invoke-ToolboxElevated { $Command }

        Set-TimeSource -TimeServer example.org | Should -Be 'Set-TimeSource'
        Sync-ComputerTime | Should -Be 'Sync-ComputerTime'

        Should -Invoke Invoke-ToolboxElevated -Exactly -Times 1 -ParameterFilter {
            $Command -eq 'Set-TimeSource' -and $Argument.Count -eq 1 -and $Argument.TimeServer[0] -eq 'example.org'
        }
        Should -Invoke Invoke-ToolboxElevated -Exactly -Times 1 -ParameterFilter {
            $Command -eq 'Sync-ComputerTime' -and $Argument.Count -eq 0
        }
    }

    It 'requests a sync without prompting or writing server configuration' {
        $platform = if ($IsWindows) { 'Windows' } elseif ($IsLinux) { 'Linux' } else { 'MacOS' }
        Sync-ComputerTime | Should -Be $platform
        Should -Invoke Read-ToolboxLine -Times 0
        Should -Invoke Set-MacTimeSource -Times 0
        Should -Invoke Set-WindowsTimeSource -Times 0
        Should -Invoke Set-LinuxTimeSource -Times 0
    }
}

Describe 'macOS network time' {
    BeforeEach {
        $script:server = 'old.example.org'
        $script:mode = 'Off'
        $script:fail = $false
        Mock Test-ToolboxAdministrator { $true }
        Mock Invoke-UnixTool {
            switch ($ArgumentList[0]) {
                '-getnetworktimeserver' { "Network Time Server: $script:server" }
                '-getusingnetworktime' { "Network Time: $script:mode" }
                '-setnetworktimeserver' { $script:server = $ArgumentList[1] }
                '-setusingnetworktime' { if (-not $script:fail) { $script:mode = $ArgumentList[1] } }
                'print' { '    state = running' }
                '-sS' { if ($script:fail) { 'sntp: Exchange failed: Timeout' } else { '+0.017832 +/- 0.051490 old.example.org 192.0.2.1' } }
                default { throw "Unexpected invocation $FileName $ArgumentList" }
            }
        }
    }

    It 'reads configured servers without requiring privileged systemsetup or claiming active synchronization' {
        Mock Test-ToolboxAdministrator { $false }
        Mock Get-Content { '# comment'; 'server example.org iburst' } -ParameterFilter { $LiteralPath -eq '/etc/ntp.conf' }
        $row = Get-MacTimeSource
        $row.Servers | Should -Be 'example.org'
        $row.Service | Should -Be 'timed (running)'
        $row.Mode | Should -Be 'Unknown'
        $row.Source | Should -BeNullOrEmpty
        Should -Invoke Invoke-UnixTool -Times 0 -ParameterFilter { $FileName -like '*systemsetup' }
    }

    It 'sets the server, enables network time and confirms both settings' {
        $row = Set-MacTimeSource 'time.nist.gov'
        $row.Mode | Should -Be 'On'
        $row.Servers | Should -Be 'time.nist.gov'
        Should -Invoke Invoke-UnixTool -Times 0 -ParameterFilter { $FileName -like '*sntp' }
    }

    It 'restores previous settings on a silent failure' {
        $script:fail = $true
        { Set-MacTimeSource 'time.nist.gov' } | Should -Throw '*did not retain*'
        $script:server | Should -Be 'old.example.org'
        $script:mode | Should -Be 'Off'
    }

    It 'uses the configured server once and leaves automatic time settings alone' {
        (Sync-MacComputerTime).SyncResult | Should -Match '0\.017832'
        Should -Invoke Invoke-UnixTool -Times 1 -ParameterFilter {
            $FileName -eq '/usr/bin/sntp' -and ($ArgumentList -join ' ') -eq '-sS -n 1 -t 10 old.example.org'
        }
        Should -Invoke Invoke-UnixTool -Times 0 -ParameterFilter { $ArgumentList[0] -like '-set*' }
    }

    It 'does not report a timeout as a successful clock adjustment' {
        $script:fail = $true
        { Sync-MacComputerTime } | Should -Throw '*Timeout*'
        $script:server = '-d'
        { Sync-MacComputerTime } | Should -Throw '*DNS name*'
        Should -Invoke Invoke-UnixTool -Times 1 -Exactly -ParameterFilter { $FileName -like '*sntp' }
    }
}
