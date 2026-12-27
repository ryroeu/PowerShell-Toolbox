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

There are 90 planned checks for 86 distinct Toolbox commands. Domain joins, Group Policy reports, offboarding and server triage each have two cases. The report covers the full catalog, including tools with no planned check.

The published [historical status](../../docs/status.json) marks 69 Windows Server tools as untested or simulated. `ServerGap` selects those tools, excluding Azure DNS and SQL Server. This plan covers 59 of them, plus 27 additional tools.

| Historical gaps | Planned | Total |
| --- | ---: | ---: |
| AD users and groups | 14 | 16 |
| AD structure | 13 | 13 |
| AD computers | 3 | 5 |
| AD domain controllers | 10 | 16 |
| Directory security audits | 4 | 4 |
| Certificate enrollment | 1 | 1 |
| Windows DNS and DHCP | 10 | 10 |
| Hyper-V | 4 | 4 |
| **Total** | **59** | **69** |

The 10 remaining gaps cover lockout and credential scenarios, leaving or repairing the domain, FSMO transfer and seizure, Kerberos key rotation, schema upgrades, database maintenance and policy cache reset. The three SQL Server tools need an instance with a test database and backup history. No test provisions a tenant, an Azure DNS zone or SQL Server.

A pass applies only to the exercised path. For example, the unlock check uses an already unlocked disabled user. The Toolbox feature checks repeat an existing installation and request removal of an absent Telnet client. DHCP checks use an isolated documentation range and a synthetic database lease. The suite sends no DHCP broadcasts. If lease seeding is unavailable, the lease report check records a skip.

## Follow-up for the 21 partial tests

The separate `-Partial` plan covers the 21 previously partial commands that can run without a Wi-Fi adapter. It leaves the original server plan unchanged. See the [Azure results by command](partial-results.md) or inspect the selection offline with

```powershell
./tests/azure/Invoke-ToolboxLab.ps1 -Partial -List | Format-Table Command, Suites, Coverage
```

For a **billable run**, follow the subscription and resource group checks under [Live run](#live-run) and use `./tests/azure/Invoke-ToolboxLab.ps1 -Partial -Run -SubscriptionId $subscriptionId`. Keep the runner connected through the 25-hour wait and final deletion. This mode cannot be combined with standalone snippets.

This plan uses two Standard_D2as_v6 machines and one Standard_E2bs_v5 machine in Germany West Central. DC01 is the only domain controller. DC02 stays a member and serves as a private VPN endpoint. SRV01 uses the Intel host for nested Hyper-V and has one extra private Standard SSD made from a Windows 11 Pro image. The test only mounts that disk offline. The two domain joins are setup records, excluded from the 21-command total.

| Checks | What the lab verifies |
| --- | --- |
| Four member checks | Install and remove a real feature, add previously absent RSAT tools and register a confirmed missing DNS record. |
| Four directory checks | Unlock a locked test account, recognize a finding on an unpublished inert certificate template, restart SRV01 through WinRM and compare a Windows LAPS expiry with AD metadata. Only this suite receives temporary Schema Admins membership in the test forest. |
| VPN | Establish a split tunnel between the two private members and verify its assigned address and the original default route. |
| Three offline image checks | Service a copy of a Microsoft evaluation WIM, apply a public KMS client key after an offline edition change on the separate Windows 11 disk, and build and inspect a separate installation ISO. |
| Advanced startup | Boot an isolated nested guest with no adapter, run the command at its desktop, read the recovery menu from the Hyper-V console and verify a return to Windows. |
| Three installation checks | Reapply the same public KMS client key on an already licensed matching image, install packaged PowerShell using WinGet and discover SQL Server Express. |
| Three maintenance checks | Use the VM agent to clear a suspended test download, remove a registered app under the test user and reset WMI on SRV01 as its final operation. |
| Two age-based checks | Use the one-day thresholds with a previously signed-in member computer and an unrefreshed timestamped DNS record. Compare against new or static controls. |

The WinGet check runs before domain join because MSIX installation requires a signed-in user. SRV01 creates a local standard user that expires in 30 minutes. Windows temporarily stores its generated password in Winlogon for one sign-in. The agent restores the previous sign-in settings before installing the package. It removes the task and user and checks cleanup before submitting join credentials.

This mode also needs outbound access to Microsoft downloads for installation media, the ADK, an update package, WinGet and SQL Express. A missing prerequisite can produce a skip. Check each outcome in `coverage.csv`.

The runner records the original member ID and DNS timestamp, verifies that all three VMs are deallocated, then waits 25 hours. Disks and networking remain billable. Only DC01 restarts. The follow-up runs locally under its VM agent after the temporary domain account expires. It verifies the original records and their ages before testing. The runner removes the stack after the follow-up. If interrupted, inspect the lab ID and follow [Evidence and recovery](#evidence-and-recovery).

## Include the standalone scripts

Pass `-SnippetRoot ../powershell` to use the sibling checkout. Without that argument the runner only tests the Toolbox. Both modes use the same deployment and cleanup safeguards.

```powershell
./tests/azure/Invoke-ToolboxLab.ps1 -SnippetRoot ../powershell
$inventory = ./tests/azure/Invoke-ToolboxLab.ps1 -List -SnippetRoot ../powershell
$inventory | Group-Object Coverage
$inventory | Where-Object Coverage -ne Planned | Format-Table Command, Detail -Wrap
```

The runner inventories the sibling checkout and packages only the files called by reviewed tests. [The checksum list](snippets.sha256) pins 119 scripts by content, including the revised Repadmin, Group Policy and DHCP scripts. Review any changes to a script and its corresponding fixture before updating its SHA-256 entry. Use the original file bytes, including line endings. Missing required scripts or changed hashes stop the run before deployment.

1. Run the Toolbox suites and save the Toolbox report.
2. Run the standalone scripts in separate PowerShell processes on the same lab machines. Each suite uses its own fixtures. Individual checks may skip if a dependency such as a DHCP scope or published certificate template is unavailable.
3. Save both sets of results, then remove the lab stack. A failed setup still triggers cleanup.

The standalone report distinguishes planned cases, explicit skips and files outside the selected suites. Some checks cover only an empty inventory, a rejected input or an already configured setting. Read each detail before recording a script as fully tested.

## Live run

**This creates billable resources and changes a disposable domain.** Only use trusted checkouts. The guest runs the local copy of [AdminToolbox.ps1](../../AdminToolbox.ps1), the selected suites and any approved standalone scripts with administrative privileges. There is no interactive confirmation after activation.

| Setting | Value |
| --- | --- |
| Subscription and existing resource group | Both must be named `ryroeu`. Supply the subscription GUID explicitly. |
| Region and capacity | Germany West Central, six vCPUs. The default plan uses three Standard_D2as_v6 VMs. The [partial plan](#follow-up-for-the-21-partial-tests) changes one VM size and adds an offline disk. |
| Operating system | Windows Server 2025 Datacenter Gen2 with a hash-checked PowerShell 7.7.1 x64 archive |
| Security type | Trusted Launch with Secure Boot and vTPM for both controllers. SRV01 uses Standard security for nested Hyper-V. |
| Forest | `toolbox.test`, DC01 at 10.77.0.4, DC02 at 10.77.0.5 and SRV01 at 10.77.0.6 |
| Network | Separate VNet and subnet, outbound NAT with one Standard public IP, no public IP on a VM and no inbound Internet rule allowing access |
| Lifetime | Teardown starts when the run finishes or fails. Daily VM shutdown is scheduled about 23 hours after the start. |

Use an authenticated Azure CLI with Bicep, deployment stack support and permission to read regional usage and manage the lab stack, VMs, managed commands, network, disks and shutdown schedules in `ryroeu`. VM access to GitHub release downloads and Azure VM agent services is required. The runner explicitly scopes each CLI call to the supplied GUID. It checks the subscription name, cloud, resource group ID, name collisions, regional and Dasv6 family quotas before creating anything. Capacity, provider registration and regional policy can still block deployment.

```powershell
# Live only. Replace the placeholder with the GUID of ryroeu.
$subscriptionId = '<ryroeu subscription GUID>'
./tests/azure/Invoke-ToolboxLab.ps1 -Run -SubscriptionId $subscriptionId -SnippetRoot ../powershell
```

Keep the terminal open. The runner prints the unique stack name and report folder before deployment. It never switches the active subscription. It passes generated secrets to Azure CLI over stdin, uses a secure Bicep parameter for VM passwords and protected inputs for [managed Run Command](https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed). The domain test administrator expires after 23 hours. Each domain-account check runs as a one-time Windows task with no trigger. The agent sends the protected inputs through a single-use named pipe restricted to the test account and SYSTEM, waits for the result, then unregisters the task. The task command line contains no password. No Azure credentials are copied to the guests.

### What changes in the lab

1. The runner deploys the [Bicep template](main.bicep) as a uniquely named [deployment stack](https://learn.microsoft.com/azure/azure-resource-manager/bicep/deployment-stacks). The runner supplies `labId`, `adminName`, `adminPasswords` and the UTC shutdown time. The guests verify their instance metadata, subscription, group, VM name, lab tag and local marker.
2. Setup prepares all three machines in parallel, restarts both future controllers after installing the AD DS role, builds a forest on DC01, joins DC02 and SRV01 with the toolbox and promotes DC02. The promotion test uses a preinstalled role. A successful setup check requires verification after reboot.
3. The controller checks verify replication and test the password policy preset. They capture the original policy and verify its restoration, including on failure. The directory suite can enable the forest Recycle Bin and creates synthetic users, groups, OUs, sites and subnets.
4. SRV01 tests member operations, WinRM and file transfers. The network suite creates a temporary DNS zone and installs DHCP. The certificate suite installs a disposable enterprise CA and waits for RPC and directory publication. Both enrollment checks request a Machine certificate for SRV01 using default permissions. The audits inspect the WebServer template separately. Enrollment for custom WebServer names remains untested.
5. On DC01 the runner verifies controller health, GPO backup data, the computer age filter, creation of a disabled user, a pre-deletion membership CSV and differences between two unlinked policies.
6. The runner installs Hyper-V on SRV01, reboots it and checks for a running management service and an empty host. It creates a private switch and two powered-off VMs with synthetic disks. It checks virtual hardware, a copied disk, checkpoints, disk chains and role-specific event logs. After a checkpoint, the disk check waits up to 60 seconds for Hyper-V to publish the active drive path, then compares the report with the native parent path. These checks do not boot a guest OS or verify a Sysprep installation.
7. With `-SnippetRoot`, the runner continues with the standalone audit, directory, server, network and member suites in that order. The member suite can install the File Server component from the local payload on SRV01 without restarting it.

## Evidence and recovery

The runner writes `tests/azure/results/<lab-id>/report.json` and `coverage.csv` locally. The JSON contains hashes, per-machine results, errors and cleanup status. Combined runs also write `snippets.json` and `snippets.csv` in the same folder, with the source path and hash of each standalone file. The CSV has one row per tool. A tool needs every planned case to pass. Skips, failures, incomplete evidence and checks that never ran remain separate. A failed check, runner error or unverified cleanup fails the run. Review skips even after a successful exit. The runner never updates the published status page.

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
