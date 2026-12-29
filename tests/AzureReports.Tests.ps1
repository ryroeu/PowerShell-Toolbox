BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
    # Local stubs keep all reports offline, even if Az is installed and signed in.
    function Get-AzureScriptContext {
        param([string[]]$Modules)
        @{ Subscription = @{ Id = 'sub-a' }; Modules = $Modules }
    }
}

Describe 'Azure identity and security reports' {
    It 'classifies password and certificate expiry without returning credential material' {
        function Get-AzADApplication {
            param($Select, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Resources'
            $Select | Should -Be 'displayName', 'appId', 'passwordCredentials', 'keyCredentials'
            $now = [datetimeoffset]::UtcNow
            @{
                DisplayName = 'Job'
                PasswordCredentials = @(
                    @{ KeyId = 'expired'; EndDateTime = $now.AddHours(-1); SecretText = 'test-secret' }
                    @{ KeyId = 'later'; EndDateTime = $now.AddDays(15) }
                )
                KeyCredentials = @(
                    @{ KeyId = 'soon'; EndDateTime = $now.AddDays(4); Key = 'test-key' }
                    @{ KeyId = 'unknown' }
                )
            }
        }
        $rows = @(Get-AzureAppCredentialExpiry -Days 7)
        $rows.Count | Should -Be 4
        ($rows | Where-Object CredentialId -EQ 'expired').Assessment | Should -Be 'EXPIRED'
        ($rows | Where-Object CredentialId -EQ 'unknown').Assessment | Should -Be 'UNKNOWN_EXPIRY'
        ($rows | Where-Object Assessment -EQ 'EXPIRING_SOON').CredentialType | Should -Be 'CERTIFICATE'
        ($rows | Where-Object Assessment -EQ 'OK').CredentialId | Should -Be 'later'
        ($rows | ConvertTo-Json) | Should -Not -Match 'test-secret|test-key'
    }

    It 'requests Owners across scopes and falls back to the principal display name' {
        function Get-AzRoleAssignment {
            param($RoleDefinitionName, $DefaultProfile, $Scope)
            $DefaultProfile.Modules | Should -Contain 'Az.Resources'
            if ($Scope -or $RoleDefinitionName -ne 'Owner') { throw 'Unexpected scope or role.' }
            @{ SignInName = 'alex@example.org'; DisplayName = 'Alex'; Scope = '/subscriptions/sub-a' }
            @{ DisplayName = 'Group'; Scope = '/subscriptions/sub-a/resourceGroups/lab' }
        }
        $rows = @(Get-AzureOwnerAssignment)
        $rows.Principal | Should -Be 'alex@example.org', 'Group'
        $rows[1].Scope | Should -Be '/subscriptions/sub-a/resourceGroups/lab'
    }
}

Describe 'Azure monitoring reports' {
    It 'requests detailed activity events with a UTC time window, status, group and result limit' {
        function Get-AzActivityLog {
            param($DefaultProfile, $StartTime, $EndTime, $Status, $ResourceGroupName, $MaxRecord, [switch]$DetailedOutput)
            $script:query = $PSBoundParameters
            @{ Level = 'Error'; Status = $Status; ResourceGroupName = $ResourceGroupName; OperationName = 'Create' }
        }
        $row = Get-AzureActivityLog -Status Failed -ResourceGroupName lab
        $script:query.DefaultProfile.Subscription.Id | Should -Be 'sub-a'
        $script:query.EndTime.Kind | Should -Be 'Utc'
        ($script:query.EndTime - $script:query.StartTime).TotalHours | Should -Be 6
        $script:query.MaxRecord | Should -Be 100
        $script:query.DetailedOutput | Should -BeTrue
        $row.Operation | Should -Be 'Create'
        $row.ResourceGroup | Should -Be 'lab'
        $row.Status | Should -Be 'Failed'
        { Get-AzureActivityLog -MaxEvents 0 } | Should -Throw
    }

    It 'preserves workspace quotas and separate public query and ingestion policies' {
        function Get-AzOperationalInsightsWorkspace {
            param($DefaultProfile, $ResourceGroupName)
            $DefaultProfile.Modules | Should -Contain 'Az.OperationalInsights'
            @{
                ResourceGroupName = $ResourceGroupName
                RetentionInDays = 30; WorkspaceCapping = @{ DailyQuotaGb = 0.5 }
                PublicNetworkAccessForIngestion = 'Enabled'; PublicNetworkAccessForQuery = 'Disabled'
            }
        }
        $row = Get-AzureLogAnalyticsWorkspace -ResourceGroup lab
        $row.ResourceGroup | Should -Be 'lab'
        $row.RetentionDays | Should -Be 30
        $row.DailyQuotaGiB | Should -Be 0.5
        $row.PublicIngestion | Should -Be 'Enabled'
        $row.PublicQuery | Should -Be 'Disabled'
    }

    It 'formats metric alert durations and keeps all scopes' {
        function Get-AzMetricAlertRuleV2 {
            param($DefaultProfile, $ResourceGroupName)
            $DefaultProfile.Modules | Should -Contain 'Az.Monitor'
            @{
                ResourceGroup = $ResourceGroupName; Scopes = 'a', 'b'
                EvaluationFrequency = [timespan]::FromMinutes(5); WindowSize = [timespan]::FromHours(1)
            }
        }
        $row = Get-AzureMetricAlert -ResourceGroup lab
        $row.ResourceGroup | Should -Be 'lab'
        $row.Frequency | Should -Be 'PT5M'
        $row.Window | Should -Be 'PT1H'
        $row.Scopes | Should -Be 'a,b'
    }
}

Describe 'Azure network reports' {
    It 'excludes public addresses attached to a NAT gateway or an IP configuration' {
        function Get-AzureResourceList {
            param($Context, $Path)
            $Context.Subscription.Id | Should -Be 'sub-a'
            $script:publicIpPath = $Path
            @{ name = 'gateway'; properties = @{ natGateway = @{ id = 'nat' } } }
            @{ name = 'nic'; properties = @{ ipConfiguration = @{ id = 'nic' } } }
            @{ name = 'free'; id = '/subscriptions/sub-a/resourceGroups/lab/providers/example'; properties = @{} }
        }
        $rows = @(Find-AzureUnattachedPublicIP -ResourceGroup lab)
        $script:publicIpPath | Should -BeLike '/subscriptions/sub-a/resourceGroups/lab/providers/Microsoft.Network/publicIPAddresses*'
        $rows.Count | Should -Be 1
        $rows[0].Name | Should -Be 'free'
        $rows[0].ResourceGroup | Should -Be 'lab'
    }

    It 'reports network address ranges, peerings and load balancer counts in the chosen group' {
        function Get-AzVirtualNetwork {
            param($DefaultProfile, $ResourceGroupName)
            $DefaultProfile.Modules | Should -Contain 'Az.Network'
            @{
                ResourceGroupName = $ResourceGroupName; AddressSpace = @{ AddressPrefixes = '10.0.0.0/16', '10.1.0.0/16' }
                Subnets = 1..3; VirtualNetworkPeerings = @()
            }
        }
        function Get-AzLoadBalancer {
            param($DefaultProfile, $ResourceGroupName)
            $DefaultProfile.Modules | Should -Contain 'Az.Network'
            @{ ResourceGroupName = $ResourceGroupName; FrontendIpConfigurations = @(1); BackendAddressPools = 1..2; LoadBalancingRules = 1..4 }
        }
        $network = Get-AzureVirtualNetwork -ResourceGroup lab
        $network.ResourceGroup | Should -Be 'lab'
        $network.AddressPrefixes | Should -Be '10.0.0.0/16,10.1.0.0/16'
        $network.Subnets | Should -Be 3
        $network.PeeringCount | Should -Be 0
        $balancer = Get-AzureLoadBalancer -ResourceGroup lab
        $balancer.ResourceGroup | Should -Be 'lab'
        $balancer.Frontends | Should -Be 1
        $balancer.BackendPools | Should -Be 2
        $balancer.Rules | Should -Be 4
    }
}
