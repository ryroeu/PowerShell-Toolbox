# Azure follow-up for the Partial Test list

The [status page](https://pwshtoolbox.com/status/?status=partial) listed 23 commands on December 27, 2026. This run covers 21. `Get-WiFiDetail` and `New-WiFiReport` were excluded because they need Wi-Fi hardware.

**19 passed so far.** Two checks require real elapsed time. The table combines the first run with focused retries on disposable Windows machines in Azure Germany West Central. It excludes setup steps such as joining computers to the test domain. No production system was used.

| Command | Result | Observation |
| --- | --- | --- |
| `Add-ServerManagementTool` | Passed | Installed the missing DHCP administration tools. The DHCP server role stayed absent. |
| `Add-UpdateToImage` | Passed | Applied KB5087051 to a Server 2025 evaluation image and confirmed the new .NET rollup after remounting it. |
| `Add-WindowsComponent` | Passed | Installed the previously absent Telnet client and verified its state in Server Manager. |
| `Connect-VpnProfile` | Passed on retry | Connected to the private Windows IKEv2 endpoint. Verified an address from the test pool and an unchanged default route. |
| `Get-CertificateTemplateRisk` | Passed on retry | The full report detected an unresolved editor SID on an unpublished test template. The default report omitted it. No certificates were issued from it. |
| `Get-InactiveDirectoryComputer` | Pending | A member with a recorded logon is aging while deallocated. |
| `Get-LapsCoverage` | Passed on retry | After an actual Windows LAPS backup, the managed status and future expiration agreed with Active Directory. No passwords were read. |
| `Get-SqlInstance` | Passed | Matched a running SQL Server 2022 Express instance against its installed name, edition, version and patch level. |
| `Install-LatestPowerShell` | Passed on retry | Installed PowerShell 7.7.1 using WinGet in a standard local desktop session. Launched the new executable and independently verified MSIX registration. |
| `Install-ProductKey` | Passed | Reapplied the same public KMS client key to a licensed Server 2025 Datacenter VM and confirmed activation. |
| `New-UnattendedSetup` | Passed | Built and remounted a Server 2025 installation ISO. Verified the answer file, installation image and both boot loaders. The check did not run a full OS installation. |
| `Register-DnsName` | Passed | Confirmed a missing A record, requested registration and observed the correct member address on the DNS server. |
| `Remove-StaleDnsRecord` | Pending | A timestamped A record is aging in an isolated test zone. |
| `Remove-StoreApp` | Passed | Removed a registered Feedback Hub package for all users and checked the remaining registrations. |
| `Remove-WindowsComponent` | Passed | Removed the newly installed Telnet client and confirmed its payload remained available. |
| `Repair-WmiRepository` | Passed | Reset a healthy repository, verified consistency and ran a live OS query. Recovery from corruption remains untested. |
| `Reset-WindowsUpdateCache` | Passed on retry | Cleared a suspended test BITS job, verified cache backups and checked services returned to their prior state. |
| `Restart-RemoteComputer` | Passed | Restarted a member using WinRM, waited for it to return and independently verified a later boot time. |
| `Restart-ToStartupOption` | Passed on retry | Ran the command at a desktop in a disconnected Hyper-V guest. The test read the recovery menu, selected Continue and verified a new Windows boot. |
| `Set-ImageProductKey` | Passed on retry | Changed a Windows 11 Pro image to Enterprise offline. DISM accepted the public client key. The image was never booted or activated. |
| `Unlock-DirectoryUser` | Passed | Used a dedicated lockout policy and confirmed that unlocking a locked test account cleared its directory lockout flag. |

## How to interpret the results

The first domain run used Windows Server 2025. The VPN service needed time to stop, the certificate check needed a corrected directory fixture, and the LAPS check needed to wait for the backup. The update-cache test needed the VM agent's SYSTEM context. The evaluation image offered no compatible offline upgrade for the key test, so that case used a separate Windows 11 disk.

WinGet needed a working package index and an interactive user for MSIX deployment. The test used a temporary standard account and verified removal afterward. The recovery test needed a host that supported nested virtualization, a complete installation image and a console reader that handled the four-byte frame header.

All runs used the same `AdminToolbox.ps1`, SHA-256 `26251A319152EE6B2AF95B3F27EB83697F826E64087D262FFC8F51ECC45F35C3`. A pass covers the operation described in the table. The focused retries used modified test setup. The original run records retain their initial failures and skips. The [repeatable lab plan](README.md#follow-up-for-the-21-partial-tests) incorporates the setup changes.
