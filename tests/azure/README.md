# Windows Server integration lab

The default command reads local files. It lists planned coverage without loading the toolbox, signing in or calling Azure. Run it from the repository root in PowerShell 7.4 or newer.

```powershell
./tests/azure/Invoke-ToolboxLab.ps1
$plan = ./tests/azure/Invoke-ToolboxLab.ps1 -List
$plan | Where-Object ServerGap | Group-Object Coverage
$plan | Where-Object { $_.ServerGap -and $_.Coverage -ne 'Planned' } |
    Format-Table Command, Detail -Wrap
```

The [offline Pester tests](../AzureLab.Tests.ps1) exercise the runner against a fake Azure CLI. [Policy rollback tests](../AzureControllers.Tests.ps1) use an isolated in-memory directory policy. GitHub Actions only runs offline tests.

## Coverage

There are 72 distinct toolbox commands in the live plan. Two join cases and two Group Policy export cases exercise different machines. The report covers the full catalog, including tools with no planned check.

The published [historical status](../../docs/status.json) marks 69 Windows Server tools as untested or simulated. `ServerGap` selects those tools, excluding Azure DNS and SQL Server. This plan covers 55 of them, plus 17 additional tools.

| Historical gaps | Planned | Total |
| --- | ---: | ---: |
| AD users and groups | 14 | 16 |
| AD structure | 13 | 13 |
| AD computers | 3 | 5 |
| AD domain controllers | 10 | 16 |
| Directory security audits | 4 | 4 |
| Certificate enrollment | 1 | 1 |
| Windows DNS and DHCP | 10 | 10 |
| Hyper-V | 0 | 4 |
| **Total** | **55** | **69** |

The 14 remaining gaps cover lockout and credential scenarios, leaving or repairing the domain, FSMO transfer and seizure, Kerberos key rotation, schema upgrades, database maintenance, policy cache reset and four Hyper-V tools. The three SQL Server tools need an instance with a test database and backup history. No test provisions a tenant, an Azure DNS zone, SQL Server or nested VMs.

A pass applies only to the exercised path. For example, the unlock check uses an already unlocked disabled user. The feature checks repeat an existing installation. DHCP checks use an isolated documentation range and a synthetic database lease. The suite sends no DHCP broadcasts. If lease seeding is unavailable, the lease report check records a skip.

## Next lab session

**Before provisioning**, inventory all Windows Server snippets in the sibling `../powershell` repository, including those without a Toolbox equivalent. Prepare their test cases offline. The current [runner](Runner.ps1) starts cleanup when the Toolbox suites finish, so add and validate the snippet phase before launching the shared lab.

1. Finish all Toolbox testing first, including any reruns, and save the Toolbox report.
2. Reuse the same three VMs for the Windows Server snippets. Reset test data as needed and record each snippet's result separately, including the reason for any skip.
3. Save both sets of results, then tear down the lab and verify cleanup. Keep automatic cleanup on failure.

## Live run

**This creates billable resources and changes a disposable domain.** Only use a trusted checkout. The guest runs the local copy of [AdminToolbox.ps1](../../AdminToolbox.ps1) and the explicitly selected guest scripts with administrative privileges. There is no interactive confirmation after activation.

| Setting | Value |
| --- | --- |
| Subscription and existing resource group | Both must be named `ryroeu`. Supply the subscription GUID explicitly. |
| Region and capacity | Germany West Central, three Standard_D2s_v4 VMs, six vCPUs and three Standard SSD OS disks |
| Operating system | Windows Server 2025 Datacenter Gen2 with a hash-checked PowerShell 7.7.1 x64 archive |
| Forest | `toolbox.test`, DC01 at 10.77.0.4, DC02 at 10.77.0.5 and SRV01 at 10.77.0.6 |
| Network | Separate VNet and subnet, outbound NAT with one Standard public IP, no public IP on a VM and no inbound Internet rule allowing access |
| Lifetime | Teardown starts when the run finishes or fails. Daily VM shutdown is scheduled about 23 hours after the start. |

Use an authenticated Azure CLI with Bicep, deployment stack support and permission to read regional usage and manage the lab stack, VMs, managed commands, network, disks and shutdown schedules in `ryroeu`. VM access to GitHub release downloads and Azure VM agent services is required. The runner explicitly scopes each CLI call to the supplied GUID. It checks the subscription name, cloud, resource group ID, name collisions, regional and DSv4 family quotas before creating anything. Capacity, provider registration and regional policy can still block deployment.

```powershell
# Live only. Replace the placeholder with the GUID of ryroeu.
$subscriptionId = '<ryroeu subscription GUID>'
./tests/azure/Invoke-ToolboxLab.ps1 -Run -SubscriptionId $subscriptionId
```

Keep the terminal open. The runner prints the unique stack name and report folder before deployment. It never switches the active subscription. It passes generated secrets to Azure CLI over stdin, uses a secure Bicep parameter for VM passwords and protected inputs for [managed Run Command](https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed). The domain test administrator expires after 23 hours. No Azure credentials are copied to the guests.

### What changes in the lab

1. The runner deploys the [Bicep template](main.bicep) as a uniquely named [deployment stack](https://learn.microsoft.com/azure/azure-resource-manager/bicep/deployment-stacks). The runner supplies `labId`, `adminName`, `adminPasswords` and the UTC shutdown time. The guests verify their instance metadata, subscription, group, VM name, lab tag and local marker.
2. Setup builds a forest on DC01, joins DC02 and SRV01 with the toolbox and promotes DC02. A successful setup check requires verification after reboot.
3. The controller checks verify replication and test the password policy preset. They capture the original policy and verify its restoration, including on failure. The directory suite can enable the forest Recycle Bin and creates synthetic users, groups, OUs, sites and subnets.
4. SRV01 tests member operations, WinRM and file transfers. The network suite creates a temporary DNS zone and installs DHCP. The certificate suite installs a disposable enterprise CA and checks certificate enrollment. The last suite checks directory audit reports against the lab fixtures.

## Evidence and recovery

The runner writes `tests/azure/results/<lab-id>/report.json` and `coverage.csv` locally. The JSON contains hashes, per-machine results, errors and cleanup status. The CSV has one row per tool. A tool needs every planned case to pass. Skips, failures, incomplete evidence and checks that never ran remain separate. A failed check, runner error or unverified cleanup fails the run. Review skips even after a successful exit. The runner never updates the published status page.

```powershell
$labId = '<12 lowercase hex characters printed after tbx->'
$report = Get-Content "./tests/azure/results/$labId/report.json" -Raw | ConvertFrom-Json
$report.Cleanup
$report.Errors
$report.Tools | Where-Object { $_.ServerGap -and $_.Status -ne 'Passed' } |
    Format-Table Command, Status, Detail -Wrap
```

**Shutdown does not delete resources or cap cost.** A disconnected terminal, blocked deletion or incomplete deployment can leave billable resources. If cleanup is pending or uncertain, check the exact stack and lab ID in `ryroeu`. After the run has stopped, retry only that lab's cleanup.

```powershell
./tests/azure/Invoke-ToolboxLab.ps1 -RemoveLabId $labId -SubscriptionId $subscriptionId
```

Cleanup checks the target subscription, group, stack ID, ownership tags and managed resource IDs. It uses `deleteResources` on that stack and checks for remaining resource names containing the lab prefix. It preserves the resource group. If ownership checks fail or a disk remains after the stack is gone, inspect the named resources individually. Do not delete the group. The ignored results directory can contain operational details and should stay private.
