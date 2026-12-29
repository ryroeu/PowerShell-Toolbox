# PowerShell-Toolbox

[Get started](https://pwshtoolbox.com/) · [Functions](https://pwshtoolbox.com/functions/) · [Status](https://pwshtoolbox.com/status/) · [Log](https://pwshtoolbox.com/log/) · [Windows Server results](#windows-server-2025)

The toolbox offers 279 administration tools in 24 categories, from finding a MAC address to managing Active Directory, Azure, Microsoft 365 and SharePoint. Both interfaces show the command and ask you to review tools marked Change or Disruptive.

There are two ways to use it, with the same tools in both:

| File | What it is | Runs on |
| --- | --- | --- |
| `AdminToolbox.ps1` | A menu in the terminal. It contains every tool and works on its own. | Windows, Linux, macOS |
| `AdminToolboxApp.ps1` | A Windows app with a form for each tool and results in a table. It needs `AdminToolbox.ps1` in the same folder. | Windows only |

## Requirements

- **PowerShell 7.4 or later.** Windows PowerShell 5.1 cannot run either file.
- **For the app:** Windows, and PowerShell started without `-MTA`. With PowerShell 7.5 or later the app has the Windows 11 look. Older versions show the classic look.
- Some tools require [administrator access](#permissions), [extra modules](#modules) or the [SharePoint Online libraries](#sharepoint-online).

To see your version, run `$PSVersionTable.PSVersion`.

## Get started

Start in a regular PowerShell terminal. The toolbox requests administrator access only for the command that needs it. Windows uses User Account Control (UAC). macOS and Linux use `sudo`. Your session keeps its original privileges.

```powershell
git clone https://github.com/ryroeu/PowerShell-Toolbox.git
cd PowerShell-Toolbox
```

### Terminal menu

```powershell
./AdminToolbox.ps1
```

1. Type the number of a category, then the number of a tool. You can also type a word, such as `dns` or `reboot`, to search all tools.
2. Answer the questions. Press Enter to keep the value in brackets, or type `cancel` to go back. Where a list is accepted, separate values with commas or type `@file.txt` to read one item per line. Double-quote items that contain commas, for example `"a,b.txt", "c,d.txt"`. A single AD distinguished name starting with `CN=`, `OU=` or `DC=` can also be entered as-is.
3. Check the command, confirm if asked, and read the result. Type `S` to save it as CSV, JSON or text.

In the main menu, `Q` quits. In a list of tools, `B` goes back and `Q` quits.

To use the terminal menu on another computer, you only need to copy `AdminToolbox.ps1`.

### Windows app

```powershell
./AdminToolboxApp.ps1
```

Keep both files in the same folder. The app reads its tools from `AdminToolbox.ps1` and stops with an error if that file is missing.

Choose a category or search with Ctrl+F, fill in the form and select **Run**. Tools run in the background, so you can stop one while it works. You can also copy the command, save the result, or restart the app as an administrator.

### Tools as functions

Dot-source the file to load the tools into your session without opening the menu:

```powershell
. ./AdminToolbox.ps1
Get-UptimeReport
Get-Help Get-UptimeReport -Full
```

> [!WARNING]
> Direct calls skip the menu and app risk confirmations. They still request [administrator access](#permissions) when needed. Text encoding conversion needs explicit approval, and Microsoft Graph changes require a verified account and tenant. See [Operating details](#operating-details).

## Before a tool changes something

Every tool has one of three risk levels:

| Level | Tools | In the terminal menu | In the app |
| --- | --- | --- | --- |
| Read | 140 | No risk confirmation. | No risk confirmation. |
| Change | 90 | Marked `*`. Shows a warning and asks `y/n`. The default is no. | Marked "changes". Shows a warning with **Go ahead** and **Cancel**. |
| Disruptive | 49 | Marked `!`. Shows a warning and asks you to type `RUN` in capitals. | Marked "disruptive". **Go ahead** only works after you type `RUN` in capitals. |

Disruptive tools can delete data, lock people out or cut a connection. Read the warning first, because many of these changes cannot be undone.

Read tools may save reports or backups. The optional Microsoft Update registration persists after the scan. The command preview substitutes prompts for passwords, API keys and Windows product keys.

### Optional audit log

Start either interface with `-AuditDirectory` and an existing folder you control, for example `./AdminToolbox.ps1 -AuditDirectory C:\Admin\Logs`. Each session writes a JSON Lines file. Match start and finish records by `RunId`. Records include the time, local user, machine, interface, tool, risk, execution state and row count. The log omits arguments, results and error messages. Direct function calls bypass this log. A finished command can still have failures in individual rows.

## Azure

The [Azure category](https://pwshtoolbox.com/functions/?category=Azure) includes 23 functions adapted from [RYSNIPPETS/PowerShell](https://github.com/RYSNIPPETS/PowerShell/tree/0dfdedc38ab1d005d4f0890ece115c1a4dcf7eb5/Azure). The Toolbox works without the snippets checkout. It uses the active Az PowerShell context. The Azure CLI has its own sign-in and subscription.

Install the modules listed for your tools and sign in before opening the menu or app. For example, to check a subscription and list its VMs in PowerShell, run the following with your subscription ID and resource group.

```powershell
Install-PSResource -Name Az.Accounts, Az.Compute, Az.Network -Scope CurrentUser
Connect-AzAccount
Set-AzContext -SubscriptionId '<subscription-id>'
. ./AdminToolbox.ps1
Get-AzureContext
Get-AzureVM -ResourceGroup lab
```

Check **Account and subscription** in the interface you intend to use. The Windows app runs commands in a separate PowerShell session. Reports return objects that you can filter or export. Use the Toolbox save controls for CSV, JSON or text.

| Group | Functions |
| --- | --- |
| Account | `Get-AzureContext` |
| Cost management | `Get-AzureDailyCost`, `Get-AzureMonthToDateCost` |
| Functions | `Get-AzureFunctionApp`, `Get-AzureFunction`, `Watch-AzureFunctionAppLog` |
| Identity and security | `Get-AzureAppCredentialExpiry`, `Get-AzureOwnerAssignment` |
| Monitoring | `Get-AzureActivityLog`, `Get-AzureLogAnalyticsWorkspace`, `Get-AzureMetricAlert` |
| Networking | `Find-AzureUnattachedPublicIP`, `Get-AzureLoadBalancer`, `Get-AzureVirtualNetwork` |
| SQL databases | `Get-AzureSqlServer`, `Get-AzureSqlDatabase`, `Get-AzureSqlFirewallRule` |
| Storage | `Get-AzureStorageAccount`, `Get-AzureStoragePublicAccess`, `Sync-AzureStorageDirectory` |
| Virtual machines | `Get-AzureVM`, `Find-AzureUnattachedDisk`, `Stop-AzureVMByTag` |

Cost reports require Cost Management query access. The credential report reads application metadata across the tenant. Function App logs need enabled logging and Kudu access. Log output can contain sensitive data. The storage audit reports `INCOMPLETE_DATA` if it cannot read container settings.

### Azure changes

VM deallocation and blob sync **preview by default**. Previews still read Azure data. To apply a change in either interface, choose **Execute**, check the account and targets, then type `RUN`. A changed context or selection requires a new review.

- **Stop virtual machines by tag** uses a case-sensitive `Key=Value` match. Omit the resource group to search the subscription. Deallocation interrupts workloads and some charges may continue.
- **Sync a folder to Blob Storage** needs [AzCopy v10](https://learn.microsoft.com/azure/storage/common/storage-ref-azcopy-sync) on PATH, a PowerShell sign-in available to AzCopy and blob data permissions. Review the full destination URL. The account name determines the storage endpoint. Omitting `-Destination` targets the container root. With `-Delete`, an empty source can erase the entire destination. AzCopy scans again when it runs, so avoid changes to either side during the sync.

Direct calls also default to preview. To prepare a change for review, use `Get-ToolboxRunPlan` with `Execute = $true` for either command.

```powershell
$plan = Get-ToolboxRunPlan -Command Stop-AzureVMByTag -Argument @{
    Tag = 'Environment=Lab'
    ResourceGroup = 'lab'
    Execute = $true
}
$plan.Summary
```

Only after verifying the summary, assign `$parameters = $plan.Argument` and run `Stop-AzureVMByTag @parameters`. The arguments include the reviewed preview hash. Direct calls have no further confirmation prompt.

## Network time

Open **System settings → Date and time** in either interface. **Time source** shows the configured servers and the active source when available. **Set time servers** asks for the computer's region and provider, or accepts **Custom** DNS names and IP addresses. The preview shows the selected servers. Changing the source leaves the time zone alone.

| Region | Time services |
| --- | --- |
| North America | [United States (NIST)](https://tf.nist.gov/tf-cgi/servers.cgi), [Canada (NRC)](https://nrc.canada.ca/en/node/1319) |
| Europe | [Germany (PTB)](https://www.ptb.de/cms/ptb/fachabteilungen/abt9/gruppe-95/ref-952/zeitsynchronisation-von-rechnern-mit-hilfe-des-network-time-protocol-ntp.html), [United Kingdom (NPL)](https://www.npl.co.uk/products-services/time-frequency/network-time-protocol/user-guide) |
| Asia | [Japan (NICT)](https://www.nict.go.jp/sts/ntp.html) |
| Australia and Oceania | [Community NTP Pool](https://www.ntppool.org/en/zone/oceania), [New Zealand (MSL, NZ networks only)](https://www.measurement.govt.nz/about-us/official-new-zealand-time/about-time) |
| South America | [Brazil (NTP.br)](https://www.ntp.br/conteudo/estrutura/) |
| Africa | [South Africa (SANReN research network)](https://time-dev.sanren.ac.za/) |

[Australia's NMI](https://www.industry.gov.au/national-measurement-institute/nmi-services/physical-measurement-services/time-and-frequency-services) requires registration and a static IP. Registered users can enter their assigned servers under **Custom**. No region is preselected and the toolbox does no location lookup.

After dot-sourcing, use `Get-TimeSource` to inspect the current settings. Run `Set-TimeSource` to choose interactively, `Set-TimeSource -Location 'North America' -Provider 'United States (NIST)'` to select NIST directly, or `Set-TimeSource -TimeServer 'ntp.example.org'` with your own host. **Synchronize the clock now** (`Sync-ComputerTime`) uses the current source, even on a domain member. Both changes request [administrator access](#permissions) automatically. The clock may jump or adjust gradually. Check the returned status before assuming a fresh synchronization succeeded.

- **Windows** uses Windows Time. The setter also requests a sync. It respects Group Policy and protects domain time. The only domain exception is the forest root PDC emulator with `-Reliable` and the ActiveDirectory module.
- **Linux** needs one active systemd-managed time service, either systemd-timesyncd or chrony 4.x. The setter writes a timesyncd drop-in or replaces ordinary server and pool entries in the main chrony configuration, then restarts the service. It stops on conflicting sources. A manual sync restarts timesyncd or requests a fresh chrony measurement.
- **macOS** uses one server, the first listed for a regional provider. The setter enables automatic time with `systemsetup`. A manual sync uses `sntp` once. Standard users can inspect configured servers. Run as root to check whether automatic time is enabled.

## Windows Server workflows

Search the terminal or app by command name. These examples also work after dot-sourcing the toolbox.

| Task | Where to start |
| --- | --- |
| Review a fresh server | `Get-ServerSetupChecklist -ExpectedDomain example.org -Feature DNS,Hyper-V` compares the local settings and suggests tools for each step. Review the IP and DNS assignments manually. The checklist makes no changes. |
| Investigate errors | `Get-ServerTriage -ComputerName DC01,DC02 -ServerRole DomainController -Hours 6` groups recent errors and critical events beside drive space. Use `HyperV` for VM logs or `General` for System and Application only. |
| Check AD health | `Get-DomainControllerHealth` shows role owners, name resolution, service ports, replication, the Windows Time service, clock differences and recent errors. The last two checks use remoting. Inspect `Details` for incomplete checks. |
| Find unused computers | `Get-InactiveDirectoryComputer -Days 90 -SearchBase 'OU=PCs,DC=example,DC=org'` considers account creation, password changes and replicated sign-in dates. It excludes controllers and cluster virtual servers. Confirm actual use before retiring a computer. |
| Back up policy | `Backup-GroupPolicy -DestinationPath C:\Admin\Backups` creates a dated folder and a JSON manifest. Add `-Name` for a single policy. Check each status and protect the folder. |
| Compare policies | `Compare-GroupPolicySettings -ReferenceName Baseline -DifferenceName Pilot` compares reported settings. Only states and boolean values are shown. Link order, filtering and effective policy are outside the comparison. |
| Inspect checkpoints | `Get-VirtualCheckpointReport -OlderThanDays 7` lists age, parent and referenced disk bytes. Disks can be shared. The byte count does not predict space reclaimed by deletion. |
| Inspect virtual disks | Run `Get-VirtualDiskHealth -ScanPath D:\VMs -ValidateDisk` on the host. The scan follows parent chains and compares potential growth per disk with volume free space. `UnreferencedInScope` only describes this scan. Unmatched differencing disks show as `Unknown`. Recheck after checkpoint operations finish. Other hosts or backups may depend on the files. |

For changes, use the menu or app to review the command first.

- **Create a user** with `New-DirectoryUser`. Select the OU and explicitly approved security groups. The account stays disabled unless you choose `-Enable`. A generated temporary password appears in the interactive result and is redacted in toolbox exports.
- **Save memberships before offboarding** with `Remove-DepartedUser -MembershipBackupPath`. Supply a new CSV path outside any folders being deleted. This records the primary group and direct memberships visible on the chosen controller. It does not back up user data or restore the account.
- **Create a VM** with `New-VirtualMachine`. Select a hardware preset and optionally supply a detached, generalized Gen 2 VHDX via `-TemplateVhdPath`. The toolbox copies the disk and leaves the VM off. Use an ISO or specify a disk size only when creating a blank disk. Presets do not install software or server roles.

## Operating details

- **Defaults.** The terminal shows the selections that Enter accepts. The app preselects them. Clearing a list that has defaults requires a new selection. Review the final command after loading a list from a file.
- **Domain password policy.** `Set-DomainPasswordPolicy` applies a complete preset. It requires complexity and at least 12 characters, remembers nine passwords, and sets minimum and maximum ages of one and 180 days. Five failed attempts within 20 minutes lock the account for 30 minutes. Reversible password storage is disabled unless you explicitly select `-ReversibleEncryptionEnabled`. Generated reset passwords appear in the interactive result and are redacted from toolbox exports.
- **Replication reports.** `Get-ReplicationDetail -Report Partners` normally returns text. If Repadmin returns error 234, the tool retries once in CSV format. Scripts that process this report should handle both formats.
- **Text files.** `Edit-TextInFile` makes a byte-for-byte backup next to the file. UTF-8 keeps its existing BOM convention. Other encodings require approval to save the edited file as UTF-8. An unmarked file is tried as UTF-8 first, then Windows-1252 is proposed. If that assumption is wrong, cancel and use `-SourceEncoding` with the correct encoding. For unattended conversions pass `-ConvertToUtf8`. Invalid marked text is rejected.
- **Expired certificates.** [Review and back up individual certificates](#expired-certificate-cleanup) before removal. A path-only call now previews the selection. Linux cleanup skips symbolic links.
- **Windows capabilities.** Run `Get-LocalWindowsCapability` to list all capabilities. Filter by name with `-Name 'Rsat.*'` or show installed items with `-InstalledOnly`. Pass one or more full names to `Add-LocalWindowsCapability -Name` or `Remove-LocalWindowsCapability -Name`. Both check all names before making changes and report the resulting state and any required restart. If an RSAT tool is missing from the list, try "Add a Windows management tool (RSAT)", which also checks Windows features.
- **Windows Update.** `Get-AvailableUpdate -IncludeMicrosoftProduct` requests administrator access to register Microsoft Update. A normal scan omits this step.
- **Partial failures.** Results from successful computers remain available after an error. Stopping a tool or receiving an error does not roll back earlier changes. Inspect the error messages and per-item results before retrying.

### Expired certificate cleanup

In **Certificates → Delete expired certificates**, leave the path blank to scan your Windows Personal store (`Cert:\CurrentUser\My`), your macOS login keychain, or the Linux certificate folders shown on this computer. Enter a specific location to change the scope. Windows computer stores and the macOS System keychain require an explicit path.

Enter numbers separated by commas or type `All` to select every eligible certificate from this scan. Press Enter to cancel. In the Windows app, check individual boxes or choose **Select all eligible**, then uncheck any exceptions. Nothing is selected initially. Protected certificates are always skipped.

Review the selected locations, thumbprints and warnings, then type `RUN` to proceed. An expired certificate can still be needed to read encrypted data or run a service. Automatic recovery is not guaranteed.

Toolbox protects certificate authorities, Windows trust stores, detected private keys, known service bindings and files with additional data. It checks HTTP.sys (including IIS), Remote Desktop and WinRM on Windows, keychain identities on macOS, and common nginx and Apache configuration files on Linux. Missing checks are reported. Other applications, separate keys and dynamic configurations can escape detection.

**Scripts** must specify a path. Review the output before passing individual selection IDs. Direct calls skip the interactive `RUN` prompt.

```powershell
$store = 'Cert:\CurrentUser\My'
$review = @(Remove-ExpiredCertificate -Path $store)
$review | Format-Table Number, Subject, Expires, Location, PrivateKey, Status
# Example only, after independently verifying certificate number 2
$chosen = $review | Where-Object { $_.Number -eq 2 -and $_.CanDelete }
if ($chosen) { Remove-ExpiredCertificate -Path $store -SelectionId $chosen.SelectionId }
```

Each ID identifies the reviewed location and exact certificate contents. A changed or protected selection requires another review. Before deleting anything, Toolbox verifies backups of all selections in a new subfolder of `$HOME/PowerShell-Toolbox/CertificateBackups` or your chosen `-BackupFolder`. If verification fails, deletion stops.

**Recovery.** Match the backup file to its original location in `restore.json` and check its SHA-256 with `Get-FileHash`. On Linux, copy the file back to the original path after checking for a replacement. For Windows or macOS, give the backup a `.cer` extension and import it into the recorded store or keychain. Backups preserve the public certificate or original single-certificate file. They do not restore private keys, permissions, trust settings or application bindings.

### Microsoft Graph changes

The menu and app show the signed-in account, tenant and targets before a Graph change. A bulk deletion is limited to the reviewed IDs. Changed rename files and changed sign-ins require a fresh review.

For direct calls, inspect the plan before passing its arguments to the named command.

```powershell
$plan = Get-CloudWritePlan -Command Rename-CloudUser -Argument @{
    User = 'old@example.org'
    NewName = 'new@example.org'
}
$plan.Summary
```

After checking the account, tenant and targets, use the reviewed arguments to apply the change.

```powershell
$parameters = $plan.Argument
Rename-CloudUser @parameters
```

## Platforms

| Platform | Tools |
| --- | --- |
| Windows | 279 |
| Linux | 96 |
| macOS | 95 |

These counts describe the platforms listed in the catalog. The [test history by function](https://pwshtoolbox.com/status/) shows which platforms and options were exercised. Tools that need a different platform, a newer PowerShell version or a missing module stay in the list in gray, with the reason. Some Windows tools also need a particular edition, a server role or a domain.

## Tool categories

The last column counts the tools also listed for Linux. macOS has the same ones, except "MAC addresses" in Networking.

| Category | Tools | Examples | Linux |
| --- | --- | --- | --- |
| Networking | 27 | IP addresses, port and website tests, network scan, DNS, DHCP, VPN, Wi-Fi | 14 |
| System inventory | 8 | Hardware, BIOS, disks, drivers, installed programs, uptime | 3 |
| Services and processes | 6 | Start and stop services, find service accounts, close programs | 3 |
| Monitoring and event logs | 10 | Pending restarts, disk space, event logs, email alerts | 1 |
| Files and folders | 9 | Find duplicates, compare CSV files, rename in bulk, delete temporary files | 8 |
| Users and profiles | 7 | Local accounts, signed-in users, user profiles | 0 |
| System settings | 23 | Registry values, time, Windows features and capabilities, RSAT, Store apps, restarts | 4 |
| Windows Update | 6 | Find and install updates, repair Windows Update, update an offline image | 0 |
| PowerShell modules | 9 | Install and clean up modules, update PowerShell, execution policy | 5 |
| Remote management | 9 | PowerShell remoting, Remote Desktop, SSH, copy files to computers | 0 |
| Security audits | 15 | Missing fixes, BitLocker, open ports, Kerberos, LAPS, secrets in files | 3 |
| Security settings | 9 | Firewall, BitLocker, User Account Control, CredSSP | 0 |
| Certificates | 8 | List, check, import, export, request and delete certificates | 3 |
| AD users and groups | 17 | User reports, unlock, password reset, unused accounts, group members | 0 |
| AD computers | 6 | Join or leave a domain, check and repair the domain trust | 0 |
| AD structure | 13 | Organizational units, deleted objects, sites and subnets | 0 |
| AD domain controllers | 20 | FSMO roles, replication, password policy, KRBTGT, Group Policy | 0 |
| DNS and DHCP servers | 12 | DNS records, DHCP scopes and leases, Azure DNS | 1 |
| Hyper-V | 6 | List and create virtual machines, network adapters, checkpoints | 0 |
| SQL Server | 3 | Databases, last backups, installed versions | 2 |
| Deployment and licensing | 5 | Windows activation, product keys, unattended installation | 0 |
| Microsoft 365 and Entra | 19 | Licenses, deleted users, app permissions, multifactor sign-in, mailbox auditing | 17 |
| SharePoint | 9 | Sites, users, site locks, recycle bin | 9 |
| Azure | 23 | Accounts, costs, Function Apps, identity, monitoring, networking, SQL, storage and VMs | 23 |

## Modules

Most tools need no extra module. These do:

| Module | Used for | How to get it |
| --- | --- | --- |
| `ActiveDirectory` | 45 tools in the AD categories and Security audits | "Add a Windows management tool (RSAT)", or use a domain controller |
| `GroupPolicy` | Group Policy backups, comparisons and reports | "Add a Windows management tool (RSAT)", or use a domain controller |
| `DnsServer` | DNS server tools | "Add a Windows management tool (RSAT)", or use a DNS server |
| `DhcpServer` | DHCP server tools | "Add a Windows management tool (RSAT)", or use a DHCP server |
| `ServerManager` | Windows Server roles, features and management tools, including AD DS and DHCP | Comes with Windows Server |
| `Hyper-V` | Hyper-V tools | "Turn on a Windows feature" |
| `Storage` | Host volume capacity for virtual disk checks | Comes with Windows |
| `BitLocker` | Turning off BitLocker | "Turn on a Windows feature" |
| `Microsoft.Graph.Authentication` | 12 Microsoft 365 and Entra tools | "Install a PowerShell module" |
| `ExchangeOnlineManagement` | 3 mailbox tools | "Install a PowerShell module" |
| `SqlServer` | Listing databases and backups | "Install a PowerShell module" |
| `Az.Accounts` | All [Azure tools](#azure) | "Install a PowerShell module" |
| `Az.Compute`, `Az.Network`, `Az.Resources`, `Az.Monitor`, `Az.OperationalInsights`, `Az.Sql`, `Az.Storage` | [Azure service tools](https://pwshtoolbox.com/functions/?category=Azure) as listed per function | "Install a PowerShell module" |
| `Az.Dns` | Azure DNS tool | "Install a PowerShell module" |
| `Microsoft.PowerShell.PSResourceGet` | Listing and installing modules | Run `Install-Module Microsoft.PowerShell.PSResourceGet -Scope CurrentUser` from a session with PowerShellGet |

The names in quotes are tools in the toolbox, so you can search for them there. "Install a PowerShell module" uses the PowerShell Gallery. "Install or update PowerShell" needs WinGet.

### SharePoint Online

All nine SharePoint tools support commercial SharePoint Online URLs under `sharepoint.com`. They use Microsoft's [SharePoint Client Object Model for .NET Standard](https://www.nuget.org/packages/Microsoft.SharePointOnline.CSOM/16.1.27911.12000) and [Microsoft Authentication Library for .NET](https://www.nuget.org/packages/Microsoft.Identity.Client/4.94.0). The toolbox does not download these libraries.

To prepare the libraries, review [SharePointSdk.csproj](scripts/SharePointSdk.csproj) and run this command from the repository root. Only this setup step needs the [.NET SDK](https://dotnet.microsoft.com/download) 8 or later.

```powershell
dotnet publish ./scripts/SharePointSdk.csproj --configuration Release --source https://api.nuget.org/v3/index.json --output (Join-Path $HOME '.sharepoint-sdk')
```

To use another folder, set `$env:SHAREPOINT_SDK_PATH` to the absolute path of the folder containing the published DLLs before starting the toolbox.

For a single-tenant Microsoft Entra app, configure `http://localhost` as a mobile and desktop redirect URI. Supply the application ID with `-ClientId` and the tenant ID or domain with `-Tenant`. The default authority is `organizations`. Sign in with an account that can access the site and check the app's delegated SharePoint permissions.

Tenant administration calls, including the site inventory, require [admin consent for delegated SharePoint `AllSites.FullControl`](https://learn.microsoft.com/en-us/sharepoint/dev/sp-add-ins/sharepoint-admin-apis-authentication-and-authorization). Keep that permission separate from site-level reporting.

Use the site collection root URL for recycle bin commands. Review both stages with `Get-SharePointDeletedItem` and pass selected IDs to restore or delete. `-All` covers both stages across the entire collection.

## Permissions

The catalog flags 94 Windows tools that may need administrator access. Seven of them also run on Linux and macOS, where they need root. The menu and Windows app request access after you confirm any warnings. Direct function calls use the same operating system prompts. If your session already has administrator or root privileges, the command runs directly.

- **Windows.** UAC asks for an administrator's credentials or your consent, depending on your account and system policy. In the Windows app, **Stop waiting** disconnects from the elevated process. An approved operation may continue running.
- **macOS and Linux.** Run in an interactive terminal with permission to use `sudo`. The toolbox uses `sudo -k` to request fresh authentication for each privileged command. Passwordless rules still apply.

Some tools request access only for certain options. For example, `Install-GalleryModule` and `Remove-OldModuleVersion` use your account by default and request elevation with `-Scope AllUsers`. On Windows, `Add-ModuleFolder -Target Machine` and `Set-ScriptExecutionPolicy -Scope LocalMachine` change settings for the whole computer. Certificate imports to `Cert:\CurrentUser\My` run under your account.

### Remote and service permissions

- **Remote computers:** 45 tools can work on other computers. Many of them need PowerShell remoting to be on there and an account that is allowed to use it. "Turn on PowerShell remoting" sets it up on the computer you run it on.
- **Active Directory:** your account, or one you enter, needs rights for the task. Moving the schema role needs Schema Admins. Moving the naming role and authorizing a DHCP server need Enterprise Admins. Preparing the forest for a newer Windows Server needs both groups.
- **Google location lookup:** "Find this computer's location" needs your own Google API key with the Geolocation API turned on.
- **SharePoint.** See [SharePoint Online](#sharepoint-online) for the Microsoft libraries, app registration and delegated permissions.
- **Exchange Online and Azure DNS:** the tools open a sign-in when they need one. For the [Azure category](#azure), select your Az PowerShell subscription first.
- **Microsoft Graph:** the tools open a sign-in and ask for these permissions:

| Tools | Permissions |
| --- | --- |
| Apps with powerful permissions | `Application.Read.All`, `Directory.Read.All` |
| App secrets that expire | `Application.Read.All` |
| Multifactor sign-in of users | `AuditLog.Read.All` |
| License overview | `Organization.Read.All` |
| Give users a license, Take a license from users | `User.ReadWrite.All`, `Organization.Read.All` |
| Change a sign-in name, Change sign-in names from a file | `User.ReadWrite.All` |
| List deleted users | `User.Read.All` |
| Restore a deleted user | `User.DeleteRestore.All`, `User.Read.All` |
| Delete users for good | `User.DeleteRestore.All`, `User.Read.All` |
| Send an email | `Mail.Send` |

Use "Sign out" to end the Microsoft Graph, Exchange Online and Azure sign-ins.

## Compatibility limits

The scripts do not settle these points, so check them before you rely on them:

- **Windows versions.** The test history includes Windows 11 and Windows Server 2025 Datacenter. Check the individual tool and its prerequisites before using it on another edition or release.
- **Linux distributions and macOS versions.** None are listed. Some tools call programs that not every system has. For example, setting a static IP address on Linux uses NetworkManager (`nmcli`) and `hostnamectl`.
- **Directory and cloud roles.** Apart from the groups and permissions above, the scripts do not say which Active Directory, Entra, Exchange, SharePoint, Azure or SQL Server role each tool needs.

## Add a tool

1. Write a function in part 2 of `AdminToolbox.ps1`, with `.SYNOPSIS` and `.PARAMETER` help. The help text becomes the description and the questions.
2. Add one entry to the catalog in part 3, with its category, platform, risk and warning.
3. Run `./docs/Update-Catalog.ps1 -WorkingTree` to refresh the website catalog and README counts. Commit these files with the script. When publishing from a clean checkout, omit `-WorkingTree` to pin source links to the last script commit.

For category-by-category editing, run `./scripts/Sync-ToolboxSource.ps1 Expand`. Edit the section files in the local `.toolbox-src` directory, then run `./scripts/Sync-ToolboxSource.ps1 Build` before updating the catalog. The build checks syntax and stops if the standalone file changed independently. Commit the rebuilt `AdminToolbox.ps1`. The section files stay local.

## Website

GitHub Pages publishes [Overview](https://pwshtoolbox.com/), [Functions](https://pwshtoolbox.com/functions/), [Status](https://pwshtoolbox.com/status/) and [Log](https://pwshtoolbox.com/log/) from the [docs](docs) directory on this repository’s main branch.

Add project notes to [Log](docs/log/index.html) with the newest date first. Link to filtered results on Status using a relative URL such as `../status/?run=azure`.

To preview the site locally, serve `docs` with an HTTP server such as `python3 -m http.server 8000 --directory docs --bind 127.0.0.1` and open [localhost](http://127.0.0.1:8000/).

## Validation

### Windows Server 2025

On December 27, 2026, the expanded Windows Server 2025 Datacenter lab ran [90 checks across 86 Toolbox commands](https://pwshtoolbox.com/status/?run=server) using PowerShell 7.7.1. **89 checks passed on the first run.** The virtual disk check passed on a second host after the test was updated to wait for Hyper-V to publish the new active disk path. The lab recorded 10 explicit skips separately. The [test records](docs/server-2025.json) preserve the initial result and identify the tested scripts by SHA-256.

| What the lab verified | Result |
| --- | --- |
| Previously simulated or untested server commands | 59 of 69 now have a live check. [10 remain unverified](https://pwshtoolbox.com/status/?run=gaps), including domain recovery and schema changes. |
| Active Directory and Group Policy | Two controllers replicated a new organizational unit. The lab checked controller health, backed up policies, compared two unlinked policies and exported a test user's group memberships before deletion. |
| Hyper-V | The lab created two powered-off VMs, checked hardware presets and a private copy of a template, added a network adapter and inspected a new checkpoint. The disks contained no guest OS. |
| DNS, DHCP and remote administration | The lab checked record changes, a DHCP scope and a synthetic lease. A file copied between servers matched the original SHA-256 hash. |
| Certificate enrollment | The member received a `Machine` certificate for one DNS name. The lab verified the private key and certificate chain. Enrollment with `WebServer` or multiple DNS names remains unverified. |

Nine commands had [limited coverage](https://pwshtoolbox.com/status/?run=server&status=partial). For example, the inactive computer test checked a new computer account and controller exclusions. It did not use an account that had actually been idle for 90 days. The [earlier 73-command run](https://github.com/ryroeu/PowerShell-Toolbox/tree/b5fab933f4297f61aac3fec3e5b5314804126b39) passed all 75 planned checks.

The [integration lab guide](tests/azure/README.md) explains how to inspect the plan offline and run the billable Azure lab. A separate run of the [119 selected standalone scripts](tests/azure/snippets.sha256) in the same domain also passed. Those scripts are counted separately from the Toolbox.

### Automated regression tests

Use PowerShell 7.4 or later with Pester 5.7.1. Run these checks from the repository root.

```powershell
./docs/Update-Catalog.ps1 -Check
Invoke-Pester -Path ./tests
```

The [December 27 workflow](https://github.com/ryroeu/PowerShell-Toolbox/actions/runs/52071986449) passed 101 tests on Windows, 97 on Linux and 94 on macOS, with zero failures. These tests use disposable files and stand-ins for remote services. Some checks require a specific operating system or the sibling scripts repository. Running Pester does not provision Azure resources.

## License

[MIT](LICENSE)
