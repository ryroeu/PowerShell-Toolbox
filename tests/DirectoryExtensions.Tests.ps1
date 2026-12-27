[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares fixture data between test blocks.')]
param()

BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
}

Describe 'Directory account lifecycle' {
    BeforeAll {
        function Get-DirectoryConnection {
            param([switch]$SingleController)
            if (-not $SingleController) { throw 'Expected one controller.' }
            @{}
        }
        function Get-ADOrganizationalUnit { @{ DistinguishedName = 'OU=Staff,DC=test' } }
        function Get-ADObject { if ($state.Duplicate) { 'existing user' } }
        function Get-ADGroup {
            param($Identity)
            if ($Identity -eq 'missing') { throw 'Missing group.' }
            if ($Identity -eq 'list') { return @{ GroupCategory = 'Distribution' } }
            if ($Identity -eq 'S-1-5-21-1-2-3-513') {
                return [pscustomobject]@{ SamAccountName = 'Domain Users'; DistinguishedName = 'CN=Domain Users,DC=test'; ObjectGUID = $state.Primary }
            }
            [pscustomobject]@{ SamAccountName = 'Team'; DistinguishedName = 'CN=Team,DC=test'; ObjectGUID = $state.Group; GroupCategory = 'Security' }
        }
        function Get-ADUser { $state.User }
        function New-ADUser {
            param($Name, $Path, $Enabled, $SamAccountName)
            if ($Enabled -ne $false -or $Path -ne 'OU=Staff,DC=test' -or $SamAccountName -ne 'alice' -or $Name -ne 'Alice') { throw 'Unexpected creation arguments.' }
            $state.Steps.Add('created disabled')
            $state.User
        }
        function Set-ADAccountPassword {
            param($Identity, [securestring]$NewPassword, [switch]$Reset)
            if ($Identity -ne $state.User.ObjectGUID -or -not $NewPassword.Length -or -not $Reset) { throw 'Unexpected password arguments.' }
            if ($state.BadPassword) { throw 'Password rejected.' }
            $state.Steps.Add('password')
        }
        function Set-ADUser {
            param($Identity, [bool]$ChangePasswordAtLogon)
            if ($Identity -ne $state.User.ObjectGUID -or -not $ChangePasswordAtLogon) { throw 'Missing first sign-in requirement.' }
            $state.Steps.Add('expire')
        }
        function Add-ADGroupMember {
            param($Identity, $Members)
            if ($Identity -ne $state.Group -or $Members -ne $state.User.ObjectGUID) { throw 'Unexpected membership.' }
            if ($state.DenyGroup) { throw 'Group access denied.' }
            $state.Steps.Add('group')
        }
        function Enable-ADAccount { $state.Steps.Add('enabled') }
        function Disable-ADAccount {
            param($Identity)
            if ($Identity -ne $state.User.ObjectGUID -or -not (Test-Path -LiteralPath $state.Backup)) { throw 'Missing backup before disable.' }
            $state.Steps.Add('disabled')
        }
        function Remove-ADUser { $state.Steps.Add('deleted') }
    }

    BeforeEach {
        $arguments = @{ Name = 'Alice'; SamAccountName = 'alice'; Path = 'OU=Staff,DC=test' }
        $state = @{
            Group = [guid]::NewGuid(); Primary = [guid]::NewGuid(); Steps = [Collections.Generic.List[string]]::new()
            Backup = Join-Path $TestDrive "$([guid]::NewGuid()).csv"
            User = [pscustomobject]@{
                ObjectGUID = [guid]::NewGuid(); SamAccountName = 'alice'; DistinguishedName = 'CN=Alice,OU=Staff,DC=test'
                memberOf = @('CN=Team,DC=test'); SID = @{ AccountDomainSid = 'S-1-5-21-1-2-3' }; primaryGroupID = 513
            }
        }
    }

    It 'generates a protected temporary password, redacts the export and defaults to disabled' {
        $row = New-DirectoryUser @arguments
        $row.Enabled | Should -BeFalse
        $row.NewPassword | Should -BeOfType ([securestring])
        $row.NewPassword.Length | Should -BeGreaterOrEqual 20
        $state.Steps | Should -Be @('created disabled', 'password', 'expire')
        Export-ToolboxResult $row $state.Backup
        (Import-Csv $state.Backup).NewPassword | Should -BeExactly '[redacted]'
    }

    It 'resolves duplicate group identities once, enables last and never echoes a supplied password' {
        $secret = [Net.NetworkCredential]::new('', 'fixture-only').SecurePassword
        $row = New-DirectoryUser @arguments -NewPassword $secret -Group Team,'CN=Team,DC=test' -Enable
        $state.Steps | Should -Be @('created disabled', 'password', 'expire', 'group', 'enabled')
        $row.Groups | Should -Be 'Team'
        $row.NewPassword | Should -Be 'As entered'
        (Get-ToolboxCommandText New-DirectoryUser @{ NewPassword = $secret }) | Should -Not -Match 'fixture-only'
    }

    It 'checks duplicate names and every requested group before creating an account' {
        { New-DirectoryUser @arguments -Group Team,missing } | Should -Throw '*Missing group*'
        { New-DirectoryUser @arguments -Group list } | Should -Throw '*security group*'
        $state.Duplicate = $true
        { New-DirectoryUser @arguments -UserPrincipalName alice@example.org } | Should -Throw '*already in use*'
        $state.Steps.Count | Should -Be 0
    }

    It 'does not enable a partially configured account after <_>' -ForEach 'BadPassword', 'DenyGroup' {
        $state[$_] = $true
        { New-DirectoryUser @arguments -Group Team -Enable } | Should -Throw '*Created*disabled*'
        $state.Steps | Should -Not -Contain 'enabled'
    }

    It 'saves primary and direct memberships before disabling or deleting' {
        $row = Remove-DepartedUser -Identity alice -MembershipBackupPath $state.Backup -RemoveAccount
        $state.Steps | Should -Be @('disabled', 'deleted')
        $saved = @(Import-Csv -LiteralPath $row.MembershipBackupPath)
        $saved.Membership | Should -Be @('Primary', 'Direct')
        $saved.GroupGuid | Should -Be @("$($state.Primary)", "$($state.Group)")
        $saved[1].GroupDn | Should -Be 'CN=Team,DC=test'
    }

    It 'saves the primary membership even when there are no other groups' {
        $state.User.memberOf = @()
        $null = Remove-DepartedUser -Identity alice -MembershipBackupPath $state.Backup
        (Import-Csv $state.Backup).Membership | Should -Be 'Primary'
        $state.Steps | Should -Be @('disabled')
    }

    It 'stops before any account changes if the backup file exists or a group is unresolved' {
        'preserve' | Set-Content -LiteralPath $state.Backup
        { Remove-DepartedUser -Identity alice -MembershipBackupPath $state.Backup } | Should -Throw
        (Get-Content $state.Backup) | Should -Be 'preserve'
        $state.User.memberOf = @('missing')
        { Remove-DepartedUser -Identity alice -MembershipBackupPath "$TestDrive/missing.csv" } | Should -Throw '*Missing group*'
        $state.Steps.Count | Should -Be 0
    }

    It 'rejects a CSV inside the departing user folder' {
        $folder = New-Item -ItemType Directory -Path "$TestDrive/alice"
        { Remove-DepartedUser -Identity alice -UserDataRoot $TestDrive -MembershipBackupPath "$TestDrive/alice/groups.csv" } | Should -Throw '*outside*'
        $folder.FullName | Should -Exist
        $state.Steps.Count | Should -Be 0
    }
}

Describe 'Group Policy report comparison' {
    BeforeAll {
        function Get-GPOReport {
            param($Name, $ReportType, $Domain, $Server)
            if ($ReportType -ne 'Xml' -or $Domain -ne 'example.org' -or $Server -ne 'DC01') { throw 'Unexpected report arguments.' }
            $reports[$Name]
        }
    }
    BeforeEach {
        $arguments = @{ ReferenceName = 'old'; DifferenceName = 'new'; Domain = 'example.org'; Server = 'DC01' }
        $policy = '<a:Policy><a:Name>Login</a:Name><a:State>Enabled</a:State></a:Policy>'
        $data = '<a:Policy><a:Name>Drive</a:Name><a:State>Enabled</a:State><a:EditText><a:Value>fixture-only</a:Value></a:EditText></a:Policy>'
        $base = '<GPO xmlns="urn:policy"><Name>Old</Name><Computer><Enabled>true</Enabled><ExtensionData><Extension xmlns:a="urn:admin">{0}</Extension><Name>Templates</Name></ExtensionData></Computer><User><Enabled>true</Enabled></User></GPO>'
        $reports = @{ old = $base -f ($policy + $data); new = $base -f ($data + $policy) }
    }

    It 'ignores different identities, namespace prefixes and named policy order' {
        $reports.new = $reports.new.Replace('Old', 'New').Replace('xmlns:a', 'xmlns:q').Replace('a:', 'q:')
        @(Compare-GroupPolicySettings @arguments).Count | Should -Be 0
    }

    It 'compares sections, named states and nested values without exposing raw policy data' {
        $reports.new = $reports.new.Replace('fixture-only', 'new-secret').Replace('Enabled</a:State>', 'Disabled</a:State>').Replace('<User><Enabled>true', '<User><Enabled>false')
        $rows = @(Compare-GroupPolicySettings @arguments)
        $rows.Count | Should -Be 4
        ($rows | Where-Object Scope -EQ User).DifferenceValue | Should -Be 'false'
        ($rows | Where-Object Setting -Like '*Login').DifferenceValue | Should -Be 'Disabled'
        ($rows | Where-Object Field -EQ 'EditText/Value').ReferenceValue | Should -Be '[hidden]'
        ($rows | ConvertTo-Json) | Should -Not -Match 'fixture-only|new-secret'
    }

    It 'distinguishes removed and added fields' {
        $reports.new = $reports.new.Replace('Login', 'New login')
        $rows = @(Compare-GroupPolicySettings @arguments)
        $rows.Change | Should -Contain 'Removed'
        $rows.Change | Should -Contain 'Added'
    }

    It 'rejects a missing configuration section' {
        $reports.new = '<GPO />'
        { Compare-GroupPolicySettings @arguments } | Should -Throw '*No computer or user section*'
    }

    It 'accepts a Unicode BOM and compares preference attributes without printing their contents' {
        $reports.old = [char]0xFEFF + ($base -f '<a:Item name="profile" uid="1" password="old-secret"/>')
        $reports.new = $base -f '<a:Item name="profile" uid="2" password="new-secret"/>'
        $changes = @(Compare-GroupPolicySettings @arguments)
        $changes.Count | Should -Be 1
        $changes[0].Field | Should -Be '@password'
        ($changes | ConvertTo-Json) | Should -Not -Match 'old-secret|new-secret'
    }
}
