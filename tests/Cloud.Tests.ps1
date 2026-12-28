BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
    # All cloud calls are local stubs. The tests do not load provider modules or sign in.
    function Connect-CloudGraph { param([string[]]$Scope) $script:RequestedScope = $Scope }
    function Get-MgContext { $script:Context }
    function Invoke-MgGraphRequest {
        param($Method, $Uri, $Body, $ContentType, $OutputType)
        if ($Method -ne 'GET') {
            $script:Requests.Add("$Method $Uri")
            return
        }
        $script:Queries.Add($Uri)
        if ($Uri -like '*deletedItems/*') { return @{ value = $script:DeletedUsers } }
        if ($Uri -like '*userRegistrationDetails*') { return @{ value = $script:Registrations } }
        if ($Uri -like '*subscribedSkus') { return @{ value = @([pscustomobject]@{ skuId = 'test-sku'; skuPartNumber = 'TEST' }) } }
        if ($Uri -match '/servicePrincipals\?') { return @{ value = @(); '@odata.nextLink' = 'https://graph.microsoft.com/mock-page-2' } }
        if ($Uri -match 'mock-page-2|oauth2PermissionGrants|applications\?') { return @{ value = @() } }
        throw "Unexpected Graph request $Uri"
    }
}

Describe 'Microsoft Graph changes' {
    BeforeEach {
        $script:Context = [pscustomobject]@{ AuthType = 'Delegated'; TenantId = 'tenant-a'; Account = 'alex@example.org' }
        $script:Requests = [Collections.Generic.List[string]]::new()
        $script:Queries = [Collections.Generic.List[string]]::new()
        $script:DeletedUsers = @(
            [pscustomobject]@{ id = [guid]::NewGuid().ToString(); userPrincipalName = 'first@example.org'; deletedDateTime = '2026-01-02' }
        )
    }

    It 'turns purge-all into an explicit list of the reviewed IDs' {
        $plan = Get-CloudWritePlan Remove-DeletedCloudUser @{ All = $true }
        $plan.Summary | Should -Match 'tenant-a'
        $plan.Summary | Should -Match 'alex@example.org'
        $plan.Summary | Should -Match 'first@example.org'
        $plan.Argument.Contains('All') | Should -BeFalse
        $script:Requests.Count | Should -Be 0
        $script:DeletedUsers += [pscustomobject]@{ id = [guid]::NewGuid().ToString(); userPrincipalName = 'later@example.org'; deletedDateTime = '2026-01-03' }
        $bound = $plan.Argument
        $null = Remove-DeletedCloudUser @bound
        $script:Requests.Count | Should -Be 1
        $script:Requests[0] | Should -Be "DELETE https://graph.microsoft.com/v1.0/directory/deletedItems/$($script:DeletedUsers[0].id)"
    }

    It 'rejects a changed tenant or account before any write' {
        $bound = (Get-CloudWritePlan Rename-CloudUser @{ User = 'a@example.org'; NewName = 'b@example.org' }).Argument
        $script:Context.TenantId = 'tenant-b'
        { Rename-CloudUser @bound } | Should -Throw '*tenant-b*'
        $script:Context.TenantId = 'tenant-a'
        $script:Context.Account = 'another@example.org'
        { Rename-CloudUser @bound } | Should -Throw '*another@example.org*'
        $script:Requests.Count | Should -Be 0
    }

    It 'preserves explicit identity restrictions and snapshots recipient lists' {
        $arguments = @{ To = @('first@example.org'); Cc = @('second@example.org'); Subject = 'Test'; Body = 'Test' }
        $plan = Get-CloudWritePlan Send-CloudMail $arguments
        $arguments.To[0] = 'later@example.org'
        $plan.Argument.To[0] | Should -Be 'first@example.org'
        $plan.Targets.Count | Should -Be 2
        $arguments.ExpectedTenantId = 'tenant-b'
        { Get-CloudWritePlan Send-CloudMail $arguments } | Should -Throw '*differs*'
        $script:Requests.Count | Should -Be 0
    }

    It 'rejects an unverified direct call and an unbounded purge' {
        { Add-UserLicense -User 'a@example.org' -License TEST } | Should -Throw '*ExpectedTenantId*'
        { Remove-DeletedCloudUser -All } | Should -Throw '*Get-CloudWritePlan*'
        { Get-CloudWritePlan Restore-CloudUser @{ Id = [guid]::NewGuid() } } | Should -Throw '*not a deleted user*'
        $script:Requests.Count | Should -Be 0
    }

    It 'pins application sessions to the client ID and refuses user mailbox sends' {
        $script:Context = [pscustomobject]@{ AuthType = 'AppOnly'; TenantId = 'tenant-a'; ClientId = 'app-a' }
        $bound = (Get-CloudWritePlan Add-UserLicense @{ User = 'a@example.org'; License = 'TEST' }).Argument
        $bound.ExpectedAccount | Should -Be 'app:app-a'
        { Get-CloudWritePlan Send-CloudMail @{ To = 'a@example.org' } } | Should -Throw '*user sign-in*'
        $null = Add-UserLicense @bound
        $script:Requests.Count | Should -Be 1
        $script:Context.ClientId = 'app-b'
        { Add-UserLicense @bound } | Should -Throw '*app-b*'
        $script:Requests.Count | Should -Be 1
    }

    It 'checks all CSV rows before applying changes and detects a replacement after review' {
        $path = Join-Path $TestDrive 'changes.csv'
        'UserId,NewUserPrincipalName', 'a@example.org,b@example.org', 'bad,invalid' | Set-Content -LiteralPath $path
        { Get-CloudWritePlan Import-CloudUserName @{ Path = $path } } | Should -Throw '*Every row*'
        'UserId,NewUserPrincipalName', 'a@example.org,b@example.org' | Set-Content -LiteralPath $path
        $bound = (Get-CloudWritePlan Import-CloudUserName @{ Path = $path }).Argument
        'UserId,NewUserPrincipalName', 'a@example.org,c@example.org' | Set-Content -LiteralPath $path
        { Import-CloudUserName @bound } | Should -Throw '*CSV file changed*'
        $script:Requests.Count | Should -Be 0
        $bound = (Get-CloudWritePlan Import-CloudUserName @{ Path = $path }).Argument
        (Import-CloudUserName @bound).Result | Should -Be 'Changed'
        $script:Requests.Count | Should -Be 1
    }
}

Describe 'Cloud sign-out' {
    BeforeAll {
        function Get-Module { param($Name) $Name -eq 'Microsoft.Graph.Authentication' }
        function Disconnect-MgGraph { if ($script:CanDisconnect) { $script:Context = $null } }
    }

    It 'never reports a successful Graph sign-out while a context remains' {
        $script:Context = [pscustomobject]@{ TenantId = 'tenant-a' }
        $script:CanDisconnect = $false
        $result = @(Disconnect-CloudService -ErrorAction SilentlyContinue -ErrorVariable problems)
        $result | Should -Not -Contain 'Signed out of Microsoft Graph.'
        $problems.Count | Should -BeGreaterThan 0
        $script:CanDisconnect = $true
        @(Disconnect-CloudService) | Should -Contain 'Signed out of Microsoft Graph.'
    }
}

Describe 'Cloud reports' {
    BeforeEach { $script:Queries = [Collections.Generic.List[string]]::new() }

    It 'keeps registered methods separate from actual MFA capability' {
        $script:Registrations = @(
            [pscustomobject]@{ userPrincipalName = 'gap'; methodsRegistered = @('passKeyDeviceBound'); isMfaCapable = $false; userPreferredMethodForSecondaryAuthentication = 'push' }
            [pscustomobject]@{ userPrincipalName = 'ready'; methodsRegistered = @('passKeyDeviceBound'); isMfaCapable = $true }
            [pscustomobject]@{ userPrincipalName = 'guest'; methodsRegistered = @('mobilePhone'); isMfaCapable = $true; userType = 'guest' }
        )
        $gaps = @(Get-MfaReport -GapsOnly -ExcludeGuests)
        $gaps.Count | Should -Be 1
        $gaps[0].UserPrincipalName | Should -Be 'gap'
        $gaps[0].Rating | Should -Be 'PhishingResistant'
        $gaps[0].IsMfaCapable | Should -BeFalse
        $gaps[0].DefaultMethod | Should -Be 'push'
    }

    It 'uses the service principal page limit and follows continuation links in both reports' {
        $null = Get-AppPermissionRisk
        $null = Get-AppSecretExpiry -IncludeSaml
        @($script:Queries -match '/servicePrincipals\?.*\$top=100$').Count | Should -Be 2
        @($script:Queries -match '/mock-page-2$').Count | Should -Be 2
    }
}

Describe 'Office installer validation' {
    BeforeAll {
        function Get-AuthenticodeSignature { $script:Signature }
        function Get-OfficeInstallation { $script:Checked = $true }
        function Start-Process { throw 'Unexpected installer launch.' }
    }
    BeforeEach {
        Mock Test-ToolboxAdministrator { $true }
        $script:Checked = $false
        $path = Join-Path $TestDrive 'setup.exe'
        'test' | Set-Content -LiteralPath $path
        $certificate = [pscustomobject]@{ Publisher = 'Microsoft Corporation' }
        $certificate | Add-Member -MemberType ScriptMethod -Name GetNameInfo -Value { $this.Publisher }
        $script:Signature = [pscustomobject]@{ Status = 'Valid'; SignerCertificate = $certificate }
    }

    It 'requires both a valid signature and the exact publisher' {
        $script:Signature.Status = 'HashMismatch'
        { Uninstall-Office -SetupPath $path } | Should -Throw '*valid signature*'
        $script:Signature.Status = 'Valid'
        $script:Signature.SignerCertificate.Publisher = 'Another Microsoft Corporation'
        { Uninstall-Office -SetupPath $path } | Should -Throw '*valid signature*'
        $script:Checked | Should -BeFalse
        $script:Signature.SignerCertificate.Publisher = 'Microsoft Corporation'
        Uninstall-Office -SetupPath $path | Should -Be 'No Office products were found.'
    }
}
