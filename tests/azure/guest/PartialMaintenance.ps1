#Requires -Version 7.4
# This is the last suite on the disposable member. Never reset a controller or a shared host.
& {
    $ErrorActionPreference = 'Stop'
    $expectedComputer = 'SRV01'
    Assert-LabGuest -ComputerName $expectedComputer
    $member = Get-CimInstance -ClassName Win32_ComputerSystem
    if (-not $IsWindows -or $env:COMPUTERNAME -ne 'SRV01' -or $LabId -cnotmatch '^[a-f0-9]{12}$' -or
        $DomainName -ne 'toolbox.test' -or $member.Domain -ne $DomainName -or $member.DomainRole -ne 3 -or
        '10.77.0.6' -notin (Get-NetIPAddress -AddressFamily IPv4).IPAddress) {
        throw 'Refusing maintenance outside the disposable SRV01 member.'
    }

    # Use one nonessential Microsoft app from this VM image. No Store sign-in or downloaded packages.
    $allowed = 'Microsoft.WindowsCalculator', 'Microsoft.Paint', 'Microsoft.WindowsNotepad',
        'Microsoft.WindowsFeedbackHub', 'Microsoft.ScreenSketch', 'Microsoft.WindowsTerminal'
    $candidate = $null
    try {
        foreach ($name in $allowed) {
            $packages = @(Get-AppxPackage -AllUsers -Name $name)
            if ($packages.Count -eq 1 -and $packages[0].Name -eq $name -and $packages[0].PublisherId -eq '8wekyb3d8bbwe' -and
                -not $packages[0].NonRemovable -and -not $packages[0].IsFramework -and $packages[0].InstallLocation) {
                $candidate = $packages[0]
                break
            }
        }
    }
    catch { Add-LabResult -Command 'Remove-StoreApp' -Status Failed -Detail $_.Exception.Message }
    if ($candidate) {
        Invoke-LabCheck -Command 'Remove-StoreApp' -Detail "Verified $($candidate.Name) was installed, removed it for everyone and checked registrations." -Test {
            $name = $candidate.Name
            # A server with no interactive logons may only have a staged copy. Register it first.
            if (-not (Get-AppxPackage -Name $name)) {
                Add-AppxPackage -RegisterByFamilyName -MainPackage $candidate.PackageFamilyName
            }
            $registered = @(Get-AppxPackage -Name $name)
            Assert-Lab ($registered.Count -eq 1 -and $registered[0].PackageFullName -eq $candidate.PackageFullName) 'The test app is not registered to the lab user.'
            $removed = @(Remove-StoreApp -Name $name -RemoveFor Everyone)
            Assert-Lab ($removed.Count -eq 1 -and $removed[0].App -eq $candidate.PackageFullName -and $removed[0].RemovedFor -eq 'Everyone') 'Unexpected app removal result.'
            $remaining = @(Get-AppxPackage -Name $name -AllUsers | ForEach-Object PackageUserInformation | Where-Object InstallState -EQ 'Installed')
            Assert-Lab ($remaining.Count -eq 0 -and -not (Get-AppxPackage -Name $name)) 'The app remained registered after removal.'
        }
    }
    elseif ('Remove-StoreApp' -notin $LabResults.Command) {
        Skip-LabCheck -Command 'Remove-StoreApp' -Reason 'No allowlisted removable Microsoft app was present on this Server image.'
    }

    # No later test should depend on WMI providers that the reset might remove.
    Invoke-LabCheck -Command 'Repair-WmiRepository' -Detail 'Ran a full reset and verified repository consistency and a live operating system query.' -Test {
        Assert-LabGuest -ComputerName $expectedComputer
        $before = Get-CimInstance -ClassName Win32_OperatingSystem
        Assert-Lab ($before.CSName -eq 'SRV01' -and $before.ProductType -eq 3) 'Expected a server that is not a domain controller.'
        $result = Repair-WmiRepository -Method Reset
        Assert-Lab ($result.Healthy -eq $true) 'Repository verification failed after the reset.'
        $after = Get-CimInstance -ClassName Win32_OperatingSystem
        Assert-Lab ($after.CSName -eq 'SRV01' -and $after.BuildNumber -eq $before.BuildNumber) 'WMI did not return the same OS after the reset.'
    }
}
