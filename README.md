# PowerShell-Toolbox

[Get started](https://ryroeu.github.io/PowerShell-Toolbox/) · [Browse the tools](https://ryroeu.github.io/PowerShell-Toolbox/#functions) · [Test history](https://ryroeu.github.io/PowerShell-Toolbox/#status) · [Windows Server results](#windows-server-2025)

The toolbox offers 243 administration tools in 23 categories, from finding a MAC address to managing Active Directory, Microsoft 365 and SharePoint. Both interfaces show the command and ask you to review tools marked Change or Disruptive.

There are two ways to use it, with the same tools in both:

| File | What it is | Runs on |
| --- | --- | --- |
| `AdminToolbox.ps1` | A menu in the terminal. It contains every tool and works on its own. | Windows, Linux, macOS |
| `AdminToolboxApp.ps1` | A Windows app with a form for each tool and results in a table. It needs `AdminToolbox.ps1` in the same folder. | Windows only |

## Requirements

- **PowerShell 7.4 or later.** Windows PowerShell 5.1 cannot run either file.
- **For the app:** Windows, and PowerShell started without `-MTA`. With PowerShell 7.5 or later the app has the Windows 11 look. Older versions show the classic look.
- **For some tools:** an administrator session, or an extra module. See [Permissions](#permissions) and [Modules](#modules).

To see your version, run `$PSVersionTable.PSVersion`.

## Get started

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
> Direct calls execute immediately. The menu and app supply the risk confirmations. Text encoding conversion needs explicit approval, and Microsoft Graph changes require a verified account and tenant. See [Operating details](#operating-details).

## Before a tool changes something

Every tool has one of three risk levels:

| Level | Tools | In the terminal menu | In the app |
| --- | --- | --- | --- |
| Read | 110 | Runs straight away. | Runs straight away. |
| Change | 87 | Marked `*`. Shows a warning and asks `y/n`. The default is no. | Marked "changes". Shows a warning with **Go ahead** and **Cancel**. |
| Disruptive | 46 | Marked `!`. Shows a warning and asks you to type `RUN` in capitals. | Marked "disruptive". **Go ahead** only works after you type `RUN` in capitals. |

Disruptive tools can delete data, lock people out or cut a connection. Read the warning first, because many of these changes cannot be undone.

Read tools may save reports or backups. The optional Microsoft Update registration also runs without a prompt and persists after the scan. The command preview substitutes prompts for passwords, API keys and Windows product keys.

## Operating details

- **Defaults.** The terminal shows the selections that Enter accepts. The app preselects them. Clearing a list that has defaults requires a new selection. Review the final command after loading a list from a file.
- **Domain password policy.** `Set-DomainPasswordPolicy` applies a complete preset. It requires complexity and at least 12 characters, remembers nine passwords, and sets minimum and maximum ages of one and 180 days. Five failed attempts within 20 minutes lock the account for 30 minutes. Reversible password storage is disabled unless you explicitly select `-ReversibleEncryptionEnabled`. Generated reset passwords appear in the interactive result and are redacted from toolbox exports.
- **Replication reports.** `Get-ReplicationDetail -Report Partners` normally returns text. If Repadmin returns error 234, the tool retries once in CSV format. Scripts that process this report should handle both formats.
- **Text files.** `Edit-TextInFile` makes a byte-for-byte backup next to the file. UTF-8 keeps its existing BOM convention. Other encodings require approval to save the edited file as UTF-8. An unmarked file is tried as UTF-8 first, then Windows-1252 is proposed. If that assumption is wrong, cancel and use `-SourceEncoding` with the correct encoding. For unattended conversions pass `-ConvertToUtf8`. Invalid marked text is rejected.
- **Linux certificates.** Removing an expired certificate follows file symlinks to the actual certificate, including targets outside the selected folder. The link can remain dangling. Files containing multiple certificates or additional data such as a private key are kept.
- **Windows Update.** `Get-AvailableUpdate -IncludeMicrosoftProduct` registers Microsoft Update without asking for confirmation. A normal scan omits this step.
- **Partial failures.** Results from successful computers remain available after an error. Stopping a tool or receiving an error does not roll back earlier changes. Inspect the error messages and per-item results before retrying.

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
| Windows | 243 |
| Linux | 71 |
| macOS | 70 |

These counts describe the platforms listed in the catalog. The [test history by function](https://ryroeu.github.io/PowerShell-Toolbox/#status) shows which platforms and options were exercised. Tools that cannot run in your session stay in the list in gray, with the reason, such as "needs Windows" or "needs an administrator". Some Windows tools also need a particular edition, a server role or a domain.

## Tool categories

The last column counts the tools also listed for Linux. macOS has the same ones, except "MAC addresses" in Networking.

| Category | Tools | Examples | Linux |
| --- | --- | --- | --- |
| Networking | 27 | IP addresses, port and website tests, network scan, DNS, DHCP, VPN, Wi-Fi | 14 |
| System inventory | 8 | Hardware, BIOS, disks, drivers, installed programs, uptime | 3 |
| Services and processes | 6 | Start and stop services, find service accounts, close programs | 3 |
| Monitoring and event logs | 9 | Pending restarts, disk space, event logs, email alerts | 1 |
| Files and folders | 9 | Find duplicates, compare CSV files, rename in bulk, delete temporary files | 8 |
| Users and profiles | 7 | Local accounts, signed-in users, user profiles | 0 |
| System settings | 18 | Registry values, time, Windows features, RSAT, Store apps, restarts | 1 |
| Windows Update | 6 | Find and install updates, repair Windows Update, update an offline image | 0 |
| PowerShell modules | 9 | Install and clean up modules, update PowerShell, execution policy | 5 |
| Remote management | 9 | PowerShell remoting, Remote Desktop, SSH, copy files to computers | 0 |
| Security audits | 15 | Missing fixes, BitLocker, open ports, Kerberos, LAPS, secrets in files | 4 |
| Security settings | 9 | Firewall, BitLocker, User Account Control, CredSSP | 0 |
| Certificates | 8 | List, check, import, export, request and delete certificates | 3 |
| AD users and groups | 16 | User reports, unlock, password reset, unused accounts, group members | 0 |
| AD computers | 5 | Join or leave a domain, check and repair the domain trust | 0 |
| AD structure | 13 | Organizational units, deleted objects, sites and subnets | 0 |
| AD domain controllers | 17 | FSMO roles, replication, password policy, KRBTGT, Group Policy | 0 |
| DNS and DHCP servers | 12 | DNS records, DHCP scopes and leases, Azure DNS | 1 |
| Hyper-V | 4 | List and create virtual machines, network adapters, checkpoints | 0 |
| SQL Server | 3 | Databases, last backups, installed versions | 2 |
| Deployment and licensing | 5 | Windows activation, product keys, unattended installation | 0 |
| Microsoft 365 and Entra | 19 | Licenses, deleted users, app permissions, multifactor sign-in, mailbox auditing | 17 |
| SharePoint | 9 | Sites, users, site locks, recycle bin | 9 |

## Modules

Most tools need no extra module. These do:

| Module | Used for | How to get it |
| --- | --- | --- |
| `ActiveDirectory` | 42 tools in the AD categories and Security audits | "Add a Windows management tool (RSAT)", or use a domain controller |
| `GroupPolicy` | Group Policy report | "Add a Windows management tool (RSAT)", or use a domain controller |
| `DnsServer` | DNS server tools | "Add a Windows management tool (RSAT)", or use a DNS server |
| `DhcpServer` | DHCP server tools | "Add a Windows management tool (RSAT)", or use a DHCP server |
| `ServerManager` | Windows Server roles, features and management tools, including AD DS and DHCP | Comes with Windows Server |
| `Hyper-V` | Hyper-V tools | "Turn on a Windows feature" |
| `BitLocker` | Turning off BitLocker | "Turn on a Windows feature" |
| `Microsoft.Graph.Authentication` | 12 Microsoft 365 and Entra tools | "Install a PowerShell module" |
| `ExchangeOnlineManagement` | 3 mailbox tools | "Install a PowerShell module" |
| `PnP.PowerShell` | All SharePoint tools | "Install a PowerShell module" |
| `SqlServer` | Listing databases and backups | "Install a PowerShell module" |
| `Az.Dns` | Azure DNS tool | "Install a PowerShell module" |
| `Microsoft.PowerShell.PSResourceGet` | Listing and installing modules | Run `Install-Module Microsoft.PowerShell.PSResourceGet -Scope CurrentUser` from a session with PowerShellGet |

The names in quotes are tools in the toolbox, so you can search for them there. "Install a PowerShell module" uses the PowerShell Gallery. "Install or update PowerShell" needs WinGet.

## Permissions

- **Administrator:** 87 tools need an administrator session on Windows. Five of them also run on Linux and macOS, where they need root.
- **Remote computers:** 44 tools can work on other computers. Many of them need PowerShell remoting to be on there and an account that is allowed to use it. "Turn on PowerShell remoting" sets it up on the computer you run it on.
- **Active Directory:** your account, or one you enter, needs rights for the task. Moving the schema role needs Schema Admins. Moving the naming role and authorizing a DHCP server need Enterprise Admins. Preparing the forest for a newer Windows Server needs both groups.
- **Google location lookup:** "Find this computer's location" needs your own Google API key with the Geolocation API turned on.
- **SharePoint:** each tool asks for the client ID of your own app registration for PnP PowerShell in Entra.
- **Exchange Online and Azure:** the tools open a sign-in when they need one.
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

## Validation

### Windows Server 2025

On December 27, 2026, **all [73 planned Toolbox commands](https://ryroeu.github.io/PowerShell-Toolbox/#status?run=server) passed their checks** on Windows Server 2025 Datacenter with PowerShell 7.7.1. The [tested revision](https://github.com/ryroeu/PowerShell-Toolbox/tree/b5fab933f4297f61aac3fec3e5b5314804126b39) ran in a fresh domain after fixes to ServerManager discovery, Repadmin reports and certificate authority setup. Domain joins and Group Policy exports each ran on two machines, for 75 checks in total.

| What the lab verified | Result |
| --- | --- |
| Previously simulated or untested server commands | 55 of 69 now have a live check. [14 remain unverified](https://ryroeu.github.io/PowerShell-Toolbox/#status?run=gaps), including domain recovery, schema changes and Hyper-V. |
| Active Directory and Group Policy | The second controller received a new organizational unit. Both policy exports contained the expected policies. The lab applied all nine password policy settings and verified their restoration. |
| DNS, DHCP and remote administration | The lab checked record changes, a DHCP scope and a synthetic lease. A file copied between servers matched the original SHA-256 hash. |
| Certificate enrollment | The member received a `Machine` certificate for one DNS name. The lab verified the private key and certificate chain. Enrollment with `WebServer` or multiple DNS names remains unverified. |

Eight checks covered only part of the operation. For example, the unlock check used an already-unlocked account. The [per-command notes](https://ryroeu.github.io/PowerShell-Toolbox/#status?run=server&status=partial) explain those limits. The [earlier results](https://ryroeu.github.io/PowerShell-Toolbox/#status?run=earlier) remain available for comparison.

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
