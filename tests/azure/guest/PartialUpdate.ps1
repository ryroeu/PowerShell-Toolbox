#Requires -Version 7.4
# BITS needs a logged-on identity. Use the VM agent system account on the disposable member only.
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

    # The toolbox clears the entire BITS queue. Refuse to cancel a job that the fixture did not create.
    $busy = $false
    try { $busy = @(Get-BitsTransfer -AllUsers).Count -gt 0 }
    catch { Add-LabResult -Command 'Reset-WindowsUpdateCache' -Status Failed -Detail $_.Exception.Message }
    if ($busy) {
        Skip-LabCheck -Command 'Reset-WindowsUpdateCache' -Reason 'The BITS queue already contains unrelated work.'
    }
    elseif ('Reset-WindowsUpdateCache' -notin $LabResults.Command) {
        Invoke-LabCheck -Command 'Reset-WindowsUpdateCache' -Detail 'Canceled a suspended lab BITS job, verified the cache backups and checked service restoration.' -Test {
            $folders = @("$env:SystemRoot\SoftwareDistribution", "$env:SystemRoot\System32\catroot2" | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
            Assert-Lab ($folders.Count -gt 0) 'No update cache directories exist.'
            $scratch = [IO.Directory]::CreateTempSubdirectory("tbx-$LabId-").FullName
            $jobName = "Toolbox-$LabId-$([guid]::NewGuid())"
            try {
                $jobId = (Start-BitsTransfer -DisplayName $jobName -Source "https://www.microsoft.com/favicon.ico" -Destination "$scratch\copy.txt" -Suspended).JobId
                $running = @(Get-Service -Name BITS, wuauserv, cryptSvc | Where-Object Status -EQ Running | ForEach-Object Name)
                $queue = @(Get-BitsTransfer -AllUsers)
                Assert-Lab ($jobId -and $queue.Count -eq 1 -and $queue[0].JobId -eq $jobId -and $queue[0].JobState -eq 'Suspended') 'The queue must contain only the suspended test job.'
                $result = Reset-WindowsUpdateCache -ClearDownloadQueue
                Assert-Lab ($jobId -notin (Get-BitsTransfer -AllUsers).JobId -and -not (Test-Path -LiteralPath "$scratch\copy.txt")) 'The test job was not canceled.'
                $backups = $result.Backups -split ', '
                foreach ($folder in $folders) {
                    $pattern = '^' + [regex]::Escape($folder) + '\.\d{8}-\d{6}\.bak$'
                    $match = @($backups -match $pattern)
                    Assert-Lab ($match.Count -eq 1 -and (Test-Path -LiteralPath $match[0] -PathType Container)) "Missing backup of $folder."
                }
                foreach ($service in $running) {
                    Assert-Lab ((Get-Service -Name $service).Status -eq 'Running') "Service $service did not resume."
                }
            }
            finally {
                Get-BitsTransfer -AllUsers | Where-Object DisplayName -EQ $jobName | Remove-BitsTransfer
                Remove-Item -LiteralPath $scratch -Recurse -Force
            }
        }
    }

}
