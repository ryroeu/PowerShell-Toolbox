# PowerShell-Toolbox

A command line and graphical system administration tool for Windows, Windows Server, and M365.

The toolbox offers 243 administration tools in 23 categories, from finding a MAC address to managing Active Directory, Microsoft 365 and SharePoint. You pick a tool, it asks for each input, shows you the exact PowerShell command, and warns you before it changes anything.

There are two ways to use it, with the same tools in both:

| File | What it is | Runs on |
| --- | --- | --- |
| `AdminToolbox.ps1` | A menu in the terminal. It contains every tool and works on its own. | Windows, Linux, macOS |
| `AdminToolboxApp.ps1` | A Windows app with a form for each tool and results in a table. It needs `AdminToolbox.ps1` in the same folder. | Windows only |

## Requirements

- **PowerShell 7.0 or later.** Windows PowerShell 5.1 cannot run either file. The SharePoint tools need PowerShell 7.4 or later.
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
2. Answer the questions. Press Enter to keep the value in brackets, or type `cancel` to go back. Where a list is accepted, separate values with commas or type `@file.txt` to read them from a file.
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
Get-MacAddress -PhysicalOnly
Get-Help Find-NetworkHost -Full
```

> [!WARNING]
> The confirmations below belong to the menu and the app. A function that you call directly runs at once, without a warning or a question, and the tools do not support `-WhatIf`.

## Before a tool changes something

Every tool has one of three risk levels:

| Level | Tools | In the terminal menu | In the app |
| --- | --- | --- | --- |
| Read | 111 | Runs straight away. | Runs straight away. |
| Change | 86 | Marked `*`. Shows a warning and asks `y/n`. The default is no. | Marked "changes". Shows a warning with **Go ahead** and **Cancel**. |
| Disruptive | 46 | Marked `!`. Shows a warning and asks you to type `RUN` in capitals. | Marked "disruptive". **Go ahead** only works after you type `RUN` in capitals. |

Disruptive tools can delete data, lock people out or cut a connection. Read the warning first, because many of these changes cannot be undone.

A few Read tools do more than show information: some save a report or a backup to a file, and "Sign out" ends your cloud sign-ins. The command that the toolbox shows leaves out passwords and the Google API key, but it does include a Windows product key if you enter one.

## Platforms

| Platform | Tools |
| --- | --- |
| Windows | 243 |
| Linux | 71 |
| macOS | 70 |

Tools that cannot run in your session stay in the list in gray, with the reason, such as "needs Windows" or "needs an administrator". Some Windows tools also need a particular edition, a server role or a domain.

## Tool categories

The last column counts the tools that also work on Linux. macOS has the same ones, except "MAC addresses" in Networking.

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
| `ServerManager` | Setting up a domain controller or DHCP server | Comes with Windows Server |
| `Hyper-V` | Hyper-V tools | "Turn on a Windows feature" |
| `BitLocker` | Turning off BitLocker | "Turn on a Windows feature" |
| `Microsoft.Graph.Authentication` | 12 Microsoft 365 and Entra tools | "Install a PowerShell module" |
| `ExchangeOnlineManagement` | 3 mailbox tools | "Install a PowerShell module" |
| `PnP.PowerShell` | All SharePoint tools | "Install a PowerShell module" |
| `SqlServer` | Listing databases and backups | "Install a PowerShell module" |
| `Az.Dns` | Azure DNS tool | "Install a PowerShell module" |
| `Microsoft.PowerShell.PSResourceGet` | Listing and installing modules | See [Not confirmed](#not-confirmed) |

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
| Restore a deleted user | `User.DeleteRestore.All` |
| Delete users for good | `User.DeleteRestore.All`, `User.Read.All` |
| Send an email | `Mail.Send` |

Use "Sign out" to end the Microsoft Graph, Exchange Online and Azure sign-ins.

## Not confirmed

The scripts do not settle these points, so check them before you rely on them:

- **Windows versions.** The scripts do not list the versions of Windows and Windows Server that they support.
- **Linux distributions and macOS versions.** None are listed. Some tools call programs that not every system has. For example, setting a static IP address on Linux uses NetworkManager (`nmcli`) and `hostnamectl`.
- **Directory and cloud roles.** Apart from the groups and permissions above, the scripts do not say which Active Directory, Entra, Exchange, SharePoint, Azure or SQL Server role each tool needs.
- **`Microsoft.PowerShell.PSResourceGet`.** Four tools need this module, but the scripts do not say how to get it if your PowerShell does not include it.

## Add a tool

1. Write a function in part 2 of `AdminToolbox.ps1`, with `.SYNOPSIS` and `.PARAMETER` help. The help text becomes the description and the questions.
2. Add one entry to the catalog in part 3, with its category, platform, risk and warning.

The tool then appears in both the terminal menu and the app.

## License

[MIT](LICENSE)
