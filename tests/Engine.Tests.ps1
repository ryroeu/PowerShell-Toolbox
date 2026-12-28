BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
}

Describe 'Tool discovery and parameter handling' {
    It 'exposes every tool with a synopsis and no simulation parameter' {
        $tools = @(Get-ToolboxTool)
        $tools.Count | Should -Be $script:ToolboxCatalog.Count
        @($tools.Command | Sort-Object -Unique).Count | Should -Be $tools.Count
        @($tools | Where-Object { -not $_.Description }).Count | Should -Be 0
        @($tools | Where-Object { (Get-Command $_.Command).Parameters.ContainsKey('WhatIf') }).Count | Should -Be 0
    }

    It 'lists categories alphabetically and keeps each category in catalog order' {
        $tools = @(Get-ToolboxTool)
        $categories = $script:ToolboxCatalog.Category | Sort-Object -Unique
        $expected = foreach ($category in $categories) {
            ($script:ToolboxCatalog | Where-Object Category -EQ $category).Command
        }
        $tools.Command | Should -Be $expected
    }

    It 'reports the real default list for <Command>' -ForEach @(
        @{ Command = 'Clear-ComputerCache'; Name = 'Item'; Values = 'WindowsTemp' }
        @{ Command = 'Move-StaleDirectoryUser'; Name = 'Status'; Values = 'Disabled,Expired,Inactive' }
        @{ Command = 'Enable-FirewallProfile'; Name = 'NetworkType'; Values = 'Domain,Private,Public' }
        @{ Command = 'Update-DirectorySchema'; Name = 'Stage'; Values = 'Forest,Domain' }
        @{ Command = 'Get-EventLogSummary'; Name = 'LogName'; Values = 'System,Application' }
    ) {
        $field = Get-ToolboxParameter $Command | Where-Object Name -EQ $Name
        $field.Default -join ',' | Should -BeExactly $Values
        $field.ShowDefault | Should -BeTrue
    }

    It 'includes accepted list defaults in a terminal command' {
        Mock Read-ToolboxLine { '' }
        Mock Write-Host {}
        $bound = Read-ToolboxArgument @{ Command = 'Clear-ComputerCache' }
        (Get-ToolboxCommandText Clear-ComputerCache $bound) | Should -Be "Clear-ComputerCache -Item 'WindowsTemp'"
    }

    It 'offers AD credentials for local domain operations while hiding unused remoting credentials' {
        foreach ($command in 'Join-ComputerToWorkgroup', 'Join-ComputerToDomain', 'Get-DomainPasswordPolicy') {
            $fields = Get-ToolboxParameter $command | Where-Object Kind -EQ Credential
            ($fields | Where-Object Name -EQ Credential).RemoteOnly | Should -BeFalse
            if ($command -eq 'Join-ComputerToDomain') {
                ($fields | Where-Object Name -EQ CurrentDomainCredential).RemoteOnly | Should -BeFalse
                ($fields | Where-Object Name -EQ LocalCredential).RemoteOnly | Should -BeTrue
            }
        }
    }

    It 'preserves quoted commas, distinguished names and the reviewed list snapshot' {
        $field = Get-ToolboxParameter Move-DirectoryObject | Where-Object Name -EQ Name
        $dn = 'CN=Alex,OU=Test,DC=example,DC=org'
        $list = ConvertTo-ToolboxValue $field ('"{0}", "two, parts"' -f $dn)
        $list.Count | Should -Be 2
        $list[0] | Should -BeExactly $dn
        $list[1] | Should -BeExactly 'two, parts'
        (ConvertTo-ToolboxValue $field $dn).Count | Should -Be 1
        $path = Join-Path $TestDrive 'targets.txt'
        $dn | Set-Content -LiteralPath $path
        $plan = Get-ToolboxRunPlan Move-DirectoryObject @{ Name = ConvertTo-ToolboxValue $field "@$path" }
        'later' | Set-Content -LiteralPath $path
        $plan.Argument.Name[0] | Should -BeExactly $dn
        { ConvertTo-ToolboxValue $field '"broken, text' } | Should -Throw '*quotes*'
    }

    It 'keeps review-only values out of forms and product keys out of previews' {
        (Get-ToolboxParameter Import-CloudUserName).Name | Should -Not -Match 'Expected'
        (Get-ToolboxParameter Edit-TextInFile).Name | Should -Not -Contain 'ConvertToUtf8'
        (Get-ToolboxCommandText Install-ProductKey @{ ProductKey = 'example-key' }) | Should -Not -Match 'example-key'
    }

    It 'reports a late failure without dropping an earlier success' {
        function Get-PartialResult {
            [pscustomobject]@{ Value = 'first' }
            throw 'failure after output'
        }
        Mock Read-ToolboxLine { '' }
        Mock Write-ToolboxHeader {}
        Mock Show-ToolboxResult {}
        Mock Write-Host {}
        Invoke-ToolboxMenuTool @{ Command = 'Get-PartialResult'; Risk = 'Read'; Title = 'Fixture' }
        Should -Invoke Show-ToolboxResult -Times 1 -ParameterFilter { $InputObject[0].Value -eq 'first' }
        Should -Invoke Write-Host -ParameterFilter { $Object -like 'Finished with errors*' }
    }
}

Describe 'Password policy and exports' {
    BeforeAll {
        function Get-DirectoryConnection { @{} }
        function Get-ADDomain { @{ DistinguishedName = 'DC=example,DC=org' } }
        function Set-ADDefaultDomainPasswordPolicy {
            param($MaxPasswordAge, $LockoutDuration, $PasswordHistoryCount, $LockoutThreshold, $ReversibleEncryptionEnabled)
            $script:policy = $PSBoundParameters
        }
        function Get-ADDefaultDomainPasswordPolicy { $script:policy }
        function Get-ADFineGrainedPasswordPolicy {}
        function Get-ADUser { @{ SamAccountName = 'example'; DistinguishedName = 'CN=Test' } }
        function Set-ADAccountPassword {}
        function New-RandomPassword { 'test-fixture-only' }
    }

    It 'applies the complete preset with reversible storage off unless requested' {
        $policy = Set-DomainPasswordPolicy
        $policy.MaximumAgeDays | Should -Be 180
        $policy.LockoutAfter | Should -Be 5
        $policy.LockoutMinutes | Should -Be 30
        $policy.RememberedPasswords | Should -Be 9
        $policy.ReversibleEncryptionEnabled | Should -BeFalse
        (Set-DomainPasswordPolicy -ReversibleEncryptionEnabled).ReversibleEncryptionEnabled | Should -BeTrue
    }

    It 'keeps a generated password out of <_> exports' -ForEach @('csv', 'json', 'txt') {
        $row = Reset-DirectoryPassword -Identity example -KeepPassword
        $path = Join-Path $TestDrive "result.$_"
        Export-ToolboxResult -InputObject $row -Path $path
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Not -Match 'test-fixture-only'
        $text | Should -Match 'redacted'
        $row.NewPassword | Should -BeOfType ([securestring])
    }

    It 'keeps later CSV columns and all array entries in text output' {
        $rows = @([pscustomobject]@{ Name = 'first'; Values = 1..8 }, [pscustomobject]@{ Name = 'second'; Extra = 'later' })
        Export-ToolboxResult $rows "$TestDrive/result.csv"
        (Import-Csv "$TestDrive/result.csv")[1].Extra | Should -Be 'later'
        Export-ToolboxResult $rows "$TestDrive/result.txt"
        (Get-Content "$TestDrive/result.txt" -Raw) | Should -Match '6, 7, 8'
    }
}
