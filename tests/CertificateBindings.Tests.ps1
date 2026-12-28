[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares fixture data between setup and test blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Test-scoped Windows commands keep the binding probes offline on every platform.')]
param()

Describe 'Local Windows certificate dependencies' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')

        # Stand-ins on every platform. None of these checks should contact the host during a test.
        function Invoke-NativeTool {
            param($FileName, $ArgumentList)
            if ($FileName -ne 'netsh.exe' -or ($ArgumentList -join ' ') -ne 'http show sslcert') { throw 'Unexpected command.' }
            $httpLines
        }
        function Get-CimInstance {
            param($ClassName, $Namespace)
            if ($Namespace -ne 'root\cimv2\TerminalServices' -or $ClassName -ne 'Win32_TSGeneralSetting') { throw 'Unexpected CIM query.' }
            $settings
        }
        function Get-Service { [pscustomobject]@{ Status = $serviceStatus } }
        function Get-WSManInstance {
            param($ResourceURI, [switch]$Enumerate)
            if (-not $Enumerate -or $ResourceURI -ne 'winrm/config/listener') { throw 'Unexpected WSMan query.' }
            $listeners
        }
    }

    BeforeEach {
        $httpLines = 'SSL Certificate bindings:', '-------------------------'
        $settings = $listeners = @()
        $serviceStatus = 'Running'
    }

    It 'recognizes localized HTTP.sys values and separate Remote Desktop and WinRM listeners' {
        $httpLines += "    Zertifikathash : $('a1' * 20)  ", "Too long : $('b' * 41)", "Too short : $('c' * 39)"
        $settings = @{ TerminalName = 'RDP-Tcp'; SSLCertificateSHA1Hash = 'd2' * 20 }
        $listeners = @{ Port = 5985; CertificateThumbprint = '' }, @{ Port = 5986; CertificateThumbprint = 'e3' * 20 }
        $rows = @(Get-WindowsCertificateBinding)
        $rows.Count | Should -Be 3
        $rows[0].Thumbprint | Should -BeExactly ('A1' * 20)
        $rows[0].Description | Should -Match 'HTTP.sys'
        $rows[1].Thumbprint | Should -BeExactly ('D2' * 20)
        $rows[1].Description | Should -Match 'RDP-Tcp'
        $rows[2].Thumbprint | Should -BeExactly ('E3' * 20)
        $rows[2].Description | Should -Match 'WinRM.*5986'
    }

    It 'reports failed probes separately while retaining matches from other probes' {
        function Invoke-NativeTool { throw 'Access denied.' }
        function Get-CimInstance { throw 'Invalid namespace.' }
        $listeners = @{ Port = 5986; CertificateThumbprint = 'a' * 40 }
        $rows = @(Get-WindowsCertificateBinding)
        $rows.Count | Should -Be 3
        ($rows | Where-Object { -not $_.Thumbprint }).Description -join ' ' | Should -Match 'HTTP.sys.*Remote Desktop'
        $rows[2].Thumbprint | Should -BeExactly ('A' * 40)
    }

    It 'leaves a stopped WinRM service alone and reports the missing check' {
        $serviceStatus = 'Stopped'
        $rows = @(Get-WindowsCertificateBinding)
        $rows.Count | Should -Be 1
        $rows[0].Thumbprint | Should -BeNullOrEmpty
        $rows[0].Description | Should -Match 'WinRM'
    }
}

Describe 'Windows certificate cleanup scope' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')

        function New-StoreFixture {
            param([string]$Store, [byte]$Id, [switch]$Key)
            [pscustomobject]@{
                Location = $Store; ItemPath = "fixture:\$Store\$Id"; Subject = "CN=fixture-$Id"
                Expires = [datetime]'2020-01-01'; DaysLeft = -1; Alone = $true; HasPrivateKey = [bool]$Key
                IsAuthority = $false; Bytes = [byte[]]@(1, $Id); Thumbprint = $Id.ToString('X2') * 20
            }
        }
    }

    BeforeEach {
        $personal = 'Cert:\CurrentUser\My'
        $system = 'Cert:\LocalMachine\My'
        $other = 'Cert:\LocalMachine\WebHosting'
        $items = @()
        Mock Get-CertificateStorageType { 'Store' }
        Mock Get-CertificateItem {
            if (-not $ForRemoval) { throw 'Cleanup must request exact store locations.' }
            $items | Where-Object Location -In $Path
        }
        Mock Get-WindowsCertificateBinding {}
        Mock Test-ToolboxAdministrator { $false }
        Mock Test-ToolboxSystemStore { $Path -like 'Cert:\LocalMachine\*' }
        Mock Invoke-ToolboxElevated { throw 'Unexpected elevation.' }
        Mock Invoke-UnixTool { throw 'No keychain access allowed.' }
        Mock Remove-Item { throw 'Unexpected removal.' }
    }

    It 'defaults to the personal store and refuses recursive roots and individual item paths' {
        $plan = Get-CertificateRemovalPlan -BackupFolder $TestDrive
        $plan.Argument.Path | Should -Be @($personal)
        foreach ($invalid in 'Cert:\LocalMachine', 'Cert:\CurrentUser\', 'Cert:\CurrentUser\..', "$personal\1234") {
            { Get-CertificateRemovalPlan -Path $invalid -BackupFolder $TestDrive } | Should -Throw '*named store*'
        }
        Should -Invoke Get-CertificateItem -Exactly -Times 1
        Should -Invoke Invoke-ToolboxElevated -Times 0
    }

    It 'protects keys, known bindings and trust stores, and reports unavailable checks separately' {
        $root = 'Cert:\LocalMachine\Root'
        $items = @(
            New-StoreFixture $personal 1 -Key
            New-StoreFixture $system 2
            New-StoreFixture $root 3
            New-StoreFixture $personal 4
        )
        Mock Get-WindowsCertificateBinding {
            [pscustomobject]@{ Thumbprint = '02' * 20; Description = 'Remote Desktop listener RDP-Tcp' }
            [pscustomobject]@{ Thumbprint = ''; Description = 'Could not check WinRM listeners.' }
        }
        $plan = Get-CertificateRemovalPlan -Path $personal, $system, $root -BackupFolder $TestDrive
        $plan.Summary | Should -Match 'Could not check WinRM'
        $protected = @($plan.Candidates | Where-Object { -not $_.CanDelete })
        $protected.Count | Should -Be 3
        ($protected | Where-Object Location -EQ $personal).Status | Should -Match 'Associated private key'
        ($protected | Where-Object Location -EQ $system).Status | Should -Match 'Remote Desktop listener RDP-Tcp'
        ($protected | Where-Object Location -EQ $root).Status | Should -Match 'Windows trust store'
        foreach ($row in $protected) {
            $row.SelectionId | Should -BeNullOrEmpty
            { Complete-CertificateRemovalPlan -Plan $plan -Number $row.Number } | Should -Throw '*protected*'
        }
        ($plan.Candidates | Where-Object CanDelete).Subject | Should -Be 'CN=fixture-4'
        Should -Invoke Invoke-ToolboxElevated -Times 0
    }

    It 'elevates only selected machine certificates and keeps the personal copy under the original user' {
        $items = @(
            New-StoreFixture $personal 1
            New-StoreFixture $system 1
            New-StoreFixture $system 2
            New-StoreFixture $other 3
        )
        $plan = Get-CertificateRemovalPlan -Path $personal, $system, $other -BackupFolder $TestDrive
        $sameCertificate = @($plan.Candidates | Where-Object Subject -EQ 'CN=fixture-1')
        $sameCertificate.Count | Should -Be 2
        $userId = ($sameCertificate | Where-Object Location -EQ $personal).SelectionId
        $systemId = ($sameCertificate | Where-Object Location -EQ $system).SelectionId
        $userId | Should -Not -Be $systemId
        $chosen = Complete-CertificateRemovalPlan -Plan $plan -Number $sameCertificate.Number
        $arguments = $chosen.Argument
        $arguments.Path | Should -Not -Contain $other
        $fakeItem = $items[0].ItemPath
        Mock Remove-Item {} -ParameterFilter { $LiteralPath.Count -eq 1 -and $LiteralPath[0] -ceq $fakeItem }
        $backups = [Collections.Generic.List[string]]::new()
        Mock Invoke-ToolboxElevated {
            # The original user must already have both backups before the worker starts.
            foreach ($file in Get-ChildItem -LiteralPath $Argument.BackupFolder -Filter '*.bak') { $backups.Add($file.Name) }
        }
        $null = Remove-ExpiredCertificate @arguments
        $backups.Count | Should -Be 2
        $backups | Should -Contain "$userId.bak"
        $backups | Should -Contain "$systemId.bak"
        Should -Invoke Invoke-ToolboxElevated -Exactly -Times 1
        Should -Invoke Invoke-ToolboxElevated -Exactly -Times 1 -ParameterFilter {
            $Command -eq 'Remove-ExpiredCertificate' -and $Argument.Path.Count -eq 1 -and $Argument.Path[0] -eq $system -and
            $Argument.SelectionId.Count -eq 1 -and $Argument.SelectionId[0] -eq $systemId
        }
        Should -Invoke Remove-Item -Exactly -Times 1
        Should -Invoke Remove-Item -Exactly -Times 1 -ParameterFilter { $LiteralPath.Count -eq 1 -and $LiteralPath[0] -ceq $fakeItem }
    }

    It 'stops when a listener starts using a selected personal certificate during elevation' {
        $items = @(New-StoreFixture $personal 1; New-StoreFixture $system 2)
        $plan = Get-CertificateRemovalPlan -Path $personal, $system -BackupFolder $TestDrive
        $arguments = (Complete-CertificateRemovalPlan -Plan $plan -Number 1, 2).Argument
        $state = @{ Bound = $false }
        Mock Invoke-ToolboxElevated { $state.Bound = $true }
        Mock Get-WindowsCertificateBinding {
            if ($state.Bound) { [pscustomobject]@{ Thumbprint = '01' * 20; Description = 'HTTP.sys binding' } }
        }
        { Remove-ExpiredCertificate @arguments } | Should -Throw '*protected*'
        Should -Invoke Invoke-ToolboxElevated -Exactly -Times 1
        Should -Invoke Remove-Item -Times 0
    }
}
