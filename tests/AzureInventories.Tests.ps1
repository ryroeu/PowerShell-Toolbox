BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
    function Get-AzureScriptContext {
        param([string[]]$Modules)
        @{ Subscription = @{ Id = 'sub' }; Modules = $Modules }
    }
}

Describe 'Azure SQL reports' {
    It 'scopes the server list to the selected subscription and group and keeps the ARM state' {
        function Get-AzureResourceList {
            param($Context, $Path)
            $Context.Subscription.Id | Should -Be 'sub'
            $Path | Should -Match '^/subscriptions/sub/resourceGroups/lab%20group/providers/Microsoft.Sql/servers\?'
            @{
                id = '/subscriptions/sub/resourceGroups/lab group/providers/Microsoft.Sql/servers/app'
                name = 'app'
                properties = @{ state = 'Ready'; minimalTlsVersion = '1.2'; publicNetworkAccess = 'Disabled' }
            }
        }

        $server = Get-AzureSqlServer -ResourceGroup 'lab group'
        $server.ResourceGroup | Should -Be 'lab group'
        $server.State | Should -Be 'Ready'
        $server.MinimumTLS | Should -Be '1.2'
        $server.PublicNetwork | Should -Be 'Disabled'
    }

    It 'returns the database service objective and zone redundancy for the named server' {
        function Get-AzSqlDatabase {
            param($ServerName, $ResourceGroupName, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Sql'
            "$ResourceGroupName/$ServerName" | Should -Be 'lab/app'
            @{ DatabaseName = 'orders'; CurrentServiceObjectiveName = 'S3'; ZoneRedundant = $false }
        }

        $database = Get-AzureSqlDatabase -Server app -ResourceGroup lab
        $database.Name | Should -Be 'orders'
        $database.ServiceObjective | Should -Be 'S3'
        $database.ZoneRedundant | Should -BeFalse
    }

    It 'distinguishes Azure services, the whole IPv4 range and narrower firewall rules' {
        function Get-AzSqlServer {
            param($ResourceGroupName, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Sql'
            @{ ResourceGroupName = $ResourceGroupName; ServerName = 'app' }
        }
        function Get-AzSqlServerFirewallRule {
            param($ResourceGroupName, $ServerName, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Sql'
            "$ResourceGroupName/$ServerName" | Should -Be 'lab/app'
            @{ StartIpAddress = '0.0.0.0'; EndIpAddress = '0.0.0.0' }
            @{ StartIpAddress = '0.0.0.0'; EndIpAddress = '255.255.255.255' }
            @{ StartIpAddress = '192.0.2.1'; EndIpAddress = '192.0.2.10' }
        }

        $rules = Get-AzureSqlFirewallRule -ResourceGroup lab
        $rules.Assessment | Should -Be 'ALLOW_AZURE_SERVICES', 'OPEN_TO_INTERNET', 'REVIEW_RANGE'
    }
}

Describe 'Azure storage reports' {
    BeforeAll {
        function Get-AzStorageAccount {
            param($ResourceGroupName, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Storage'
            foreach ($name in 'public', 'blocked', 'unreadable', 'private') {
                @{
                    StorageAccountName = $name
                    ResourceGroupName = $ResourceGroupName
                    PrimaryEndpoints = @{ Blob = "https://$name.blob.example.org" }
                    AllowBlobPublicAccess = $name -eq 'public'
                    NetworkRuleSet = @{ DefaultAction = 'Deny' }
                    PublicNetworkAccess = 'Disabled'
                    EnableHttpsTrafficOnly = $true
                    Context = 'private account context'
                }
            }
        }
        function New-AzStorageContext {
            param([switch]$UseConnectedAccount, $StorageAccountName, $BlobEndpoint)
            if (-not $UseConnectedAccount -or $BlobEndpoint -ne "https://$StorageAccountName.blob.example.org") {
                throw 'Expected the connected account and its own blob endpoint.'
            }
            $StorageAccountName
        }
        function Get-AzStorageContainer {
            param($Context, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Storage'
            if ($Context -eq 'unreadable') { throw 'Access denied.' }
            if ($Context -ne 'private') { @{ Name = 'assets'; PublicAccess = 'Blob' } }
            @{ Name = 'internal'; PublicAccess = 'Off' }
        }
    }

    It 'reports account settings without returning storage contexts' {
        $accounts = Get-AzureStorageAccount -ResourceGroup lab
        $accounts[0].ResourceGroup | Should -Be 'lab'
        $accounts[0].HTTPSOnly | Should -BeTrue
        $accounts[0].PSObject.Properties.Name | Should -Not -Contain 'Context'
    }

    It 'distinguishes allowed, blocked, unreadable and private container settings' {
        $report = Get-AzureStoragePublicAccess
        $report[0].PublicContainers | Should -Be 'assets=Blob'
        $report[0].Assessment | Should -Be 'REVIEW_ANONYMOUS_BLOB_ACCESS'
        $report[1].Assessment | Should -Be 'PUBLIC_CONTAINER_CONFIGURATION_BLOCKED_AT_ACCOUNT'
        $report[2].Assessment | Should -Be 'INCOMPLETE_DATA'
        $report[3].Assessment | Should -Be 'NO_PUBLIC_CONTAINERS_FOUND'
    }
}

Describe 'Azure virtual machine reports' {
    It 'uses the instance view and resolves public addresses from other resource groups' {
        function Get-AzVM {
            param($ResourceGroupName, $DefaultProfile, [switch]$Status, $ResourceId)
            $DefaultProfile.Subscription.Id | Should -Be 'sub'
            if ($Status) {
                $ResourceId | Should -Be 'vm1'
                return @{ Statuses = @(@{ Code = 'PowerState/running'; DisplayStatus = 'VM running' }) }
            }
            $ResourceGroupName | Should -Be 'lab'
            @{ Id = 'vm1'; NetworkProfile = @{ NetworkInterfaces = @(@{ Id = 'nic1' }) } }
        }
        function Get-AzNetworkInterface {
            param($ResourceId, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Network'
            $ResourceId | Should -Be 'nic1'
            @{ IpConfigurations = @(
                @{ PrivateIpAddress = '10.0.0.4' }
                @{ PrivateIpAddress = '10.0.0.5'; PublicIpAddress = @{ Id = '/subscriptions/sub/resourceGroups/net/providers/Microsoft.Network/publicIPAddresses/ip1' } }
            ) }
        }
        function Get-AzPublicIpAddress {
            param($ResourceGroupName, $Name, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Network'
            "$ResourceGroupName/$Name" | Should -Be 'net/ip1'
            @{ IpAddress = '192.0.2.25' }
        }

        $vm = Get-AzureVM -ResourceGroup lab
        $vm.PowerState | Should -Be 'VM running'
        $vm.PrivateIPs | Should -Be '10.0.0.4,10.0.0.5'
        $vm.PublicIPs | Should -Be '192.0.2.25'
    }

    It 'only reports disks explicitly marked unattached' {
        function Get-AzDisk {
            param($ResourceGroupName, $DefaultProfile)
            $DefaultProfile.Modules | Should -Contain 'Az.Compute'
            $ResourceGroupName | Should -BeNullOrEmpty
            @{ Name = 'attached'; DiskState = 'Attached' }
            @{ Name = 'reserved'; DiskState = 'Reserved' }
            @{ Name = 'available'; DiskState = 'Unattached'; DiskSizeGB = 128 }
        }

        $disks = @(Find-AzureUnattachedDisk)
        $disks.Count | Should -Be 1
        $disks[0].Name | Should -Be 'available'
        $disks[0].SizeGiB | Should -Be 128
    }
}
