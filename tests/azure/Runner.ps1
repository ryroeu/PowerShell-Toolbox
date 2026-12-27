function New-LabContext {
    param([string]$Id, [string]$Subscription, $Plan)
    @{
        Id = $Id; Group = 'ryroeu'; Stack = "tbx-$Id"; Location = 'germanywestcentral'; Subscription = $Subscription
        Started = [datetime]::UtcNow; Attempted = $false; Cleanup = 'No deployment attempted'
        Plan = $Plan; Suites = $Plan.Suites; Machines = @('DC01', 'DC02', 'SRV01')
        Errors = [Collections.Generic.List[string]]::new()
        Results = [Collections.Generic.List[object]]::new()
        Path = "$PSScriptRoot/results/$Id"
    }
}

function Invoke-LabSetupCheck {
    param([string]$Phase, [string]$Machine)
    $case = $Lab.Plan.Cases | Where-Object { $_.Suite -eq $Phase -and $_.Machine -eq $Machine }
    $record = [pscustomobject]@{
        Suite = $Phase; Machine = $Machine; Command = $case.Command; Status = 'Failed'; Detail = ''
    }
    try {
        $null = Invoke-LabPhase -Machine $Machine -Phase $Phase
        Restart-LabMachine -Machine $Machine
        if ($Phase -eq 'Join') {
            $null = Invoke-LabPhase -Machine $Machine -Phase Ready
            $record.Detail = "Verified secure channel after restarting $Machine."
        }
        else {
            foreach ($dc in 'DC02', 'DC01') { $null = Invoke-LabPhase -Machine $dc -Phase Peers }
            $record.Detail = 'Promoted DC02 with AD DS preinstalled. Verified SYSVOL and both controllers after restart.'
        }
        $record.Status = 'Passed'
    }
    catch {
        $record.Detail = $_.Exception.Message
        throw
    }
    finally {
        $Lab.Results.Add($record)
        Save-LabReport
    }
}

function Invoke-LabPreparation {
    param([string]$Machine, $Bundle)
    Send-LabBundle -Machine $Machine -Bundle $Bundle
    $phase = if ($Lab.Plan.Partial -and $Machine -eq 'DC02') { 'PrepareEndpoint' } else { 'Prepare' }
    $null = Invoke-LabPhase -Machine $Machine -Phase $phase
}

function Wait-LabAging {
    # Keep only disk state during the aging interval, with no lab password saved to disk.
    $Lab.Credential = $null
    foreach ($node in 'SRV01','DC02','DC01') {
        if ((Assert-LabStack -Machine $node) -ne 'Succeeded') { throw 'Unexpected lab before deallocation.' }
        $target = @('--resource-group', $Lab.Group, '--name', "$($Lab.Stack)-$node")
        $null = Invoke-LabAz -Arguments (@('vm','deallocate') + $target)
        $power = Get-LabStatus -Arguments (@('vm','get-instance-view') + $target +
            @('--query', "instanceView.statuses[?starts_with(code, 'PowerState/')].code | [0]"))
        if ($power -ne 'PowerState/deallocated') { throw "$node was not deallocated." }
    }
    $Lab.AgingDueUtc = [datetime]::UtcNow.AddHours(25)
    Save-LabReport
    Write-Host "Confirmed deallocation of all three VMs. Resuming DC01 at $($Lab.AgingDueUtc.ToString('o'))."
    Start-Sleep -Seconds 90000
    Start-LabAgingCheck
}

function Start-LabAgingCheck {
    Assert-LabTarget
    foreach ($node in 'SRV01','DC02','DC01') {
        if ((Assert-LabStack -Machine $node) -ne 'Succeeded') { throw 'Unexpected lab after deallocation.' }
        $power = Get-LabStatus -Arguments @('vm','get-instance-view','--resource-group',$Lab.Group,
            '--name',"$($Lab.Stack)-$node",'--query',"instanceView.statuses[?starts_with(code, 'PowerState/')].code | [0]")
        if ($power -ne 'PowerState/deallocated') { throw "$node was no longer deallocated." }
    }
    $null = Invoke-LabAz -Arguments @('vm','start','--resource-group',$Lab.Group,'--name',"$($Lab.Stack)-DC01")
    Wait-LabAgent -Machine DC01
    $null = Invoke-LabPhase -Machine DC01 -Phase AgingReady
}

function Invoke-LabRun {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The generated one-run secret originates in memory and must be passed to the guest as a protected parameter.')]
    [CmdletBinding()]
    param($Lab, [switch]$ParallelSetup)
    $ErrorActionPreference = 'Stop'
    $bundle = New-LabBundle -Suites @($Lab.Suites.Keys) -Plan $Lab.Plan
    if ($bundle.Data.Length -gt 480000) { throw 'Lab bundle exceeds the managed command limit.' }
    $Lab.ToolboxHash = (Get-FileHash "$PSScriptRoot/../../AdminToolbox.ps1" -Algorithm SHA256).Hash
    $Lab.BundleHash = $bundle.Hash
    $Lab.Credential = [pscredential]::new('TOOLBOX\suiteadmin', (ConvertTo-SecureString (New-LabSecret) -AsPlainText -Force))
    $null = New-Item -ItemType Directory -Path $Lab.Path
    Write-Host "Lab stack $($Lab.Stack) in ryroeu. Results in $($Lab.Path)"
    Save-LabReport
    try {
        New-LabInfrastructure
        if ($ParallelSetup) {
            # Use separate runspaces only for independent preparation. Domain operations stay sequential.
            $transportPath = Join-Path $PSScriptRoot 'Transport.ps1'
            $runnerPath = Join-Path $PSScriptRoot 'Runner.ps1'
            $failures = @($Lab.Machines | ForEach-Object -ThrottleLimit 3 -Parallel {
                $ErrorActionPreference = 'Stop'
                $Lab = $using:Lab
                . $using:transportPath
                . $using:runnerPath
                try {
                    Invoke-LabPreparation -Machine $_ -Bundle $using:bundle
                }
                catch { $_.Exception.Message }
            })
            if ($failures.Count) { throw ($failures -join ' ') }
        }
        else {
            foreach ($vm in $Lab.Machines) {
                Invoke-LabPreparation -Machine $vm -Bundle $bundle
            }
        }
        # AD DS can finish installing successfully while promotion still requires a reboot.
        Restart-LabMachine -Machine DC01
        if (-not $Lab.Plan.Partial) { Restart-LabMachine -Machine DC02 }
        $null = Invoke-LabPhase -Machine DC01 -Phase Forest
        Restart-LabMachine -Machine DC01
        $null = Invoke-LabPhase -Machine DC01 -Phase Account
        # MSIX deployment needs an interactive session. Finish the temporary local login
        # and verify cleanup before sending the join credentials to this member.
        if ($Lab.Plan.Partial) {
            $null = Invoke-LabPhase -Machine SRV01 -Phase DesktopPrepare
            Restart-LabMachine -Machine SRV01
            $outputText = Invoke-LabPhase -Machine SRV01 -Phase PartialDesktop
            $packet = Read-LabPacket -OutputText $outputText -Suite PartialDesktop
            if ($packet.Error) { throw $packet.Error }
            foreach ($row in $packet.Results) {
                $Lab.Results.Add([pscustomobject]@{
                    Suite = 'PartialDesktop'; Machine = 'SRV01'; Command = $row.Command; Status = $row.Status; Detail = $row.Detail
                })
            }
            Save-LabReport
        }
        foreach ($vm in 'DC02', 'SRV01') { Invoke-LabSetupCheck -Machine $vm -Phase Join }
        if (-not $Lab.Plan.Partial) { Invoke-LabSetupCheck -Machine DC02 -Phase Promote }

        $seeded = $false
        foreach ($suite in $Lab.Suites.Keys) {
            if ($suite -eq 'PartialDesktop') { continue }
            $vm = $Lab.Suites[$suite]
            try {
                if ($suite -in 'HyperV','PartialStartup') {
                    $null = Invoke-LabPhase -Machine $vm -Phase InstallHyperV
                    Restart-LabMachine -Machine $vm
                    $null = Invoke-LabPhase -Machine $vm -Phase HyperVReady
                }
                if ($suite -eq 'PartialAging') {
                    if (-not $seeded) { throw 'No verified aging fixture. Refusing to wait or test unrelated records.' }
                    Wait-LabAging
                }
                if ($suite -eq 'PartialDirectory') {
                    try {
                        $null = Invoke-LabPhase -Machine DC01 -Phase BeginSchema
                        $outputText = Invoke-LabPhase -Machine $vm -Phase $suite
                    }
                    finally { $null = Invoke-LabPhase -Machine DC01 -Phase EndSchema }
                }
                else { $outputText = Invoke-LabPhase -Machine $vm -Phase $suite }
                $packet = Read-LabPacket -OutputText $outputText -Suite $suite
                if ($suite -eq 'SeedAging' -and -not $packet.Error) { $seeded = $true }
                foreach ($row in $packet.Results) {
                    $Lab.Results.Add([pscustomobject]@{
                        Suite = $suite; Machine = $vm; Command = $row.Command; Status = $row.Status; Detail = $row.Detail
                    })
                }
                if ($packet.Error) { $Lab.Errors.Add("$suite failed. $($packet.Error)") }
            }
            catch { $Lab.Errors.Add("$suite failed. $($_.Exception.Message)") }
            Save-LabReport
        }
    }
    catch {
        $Lab.Errors.Add($_.Exception.Message)
        Write-Warning $_.Exception.Message
        Save-LabReport
    }
    finally {
        $Lab.Credential = $null
        if ($Lab.Attempted) {
            $Lab.Cleanup = 'Deletion unverified'
            try {
                Remove-LabStack
                $Lab.Cleanup = 'Deleted'
            }
            catch {
                $Lab.Errors.Add("Cleanup of $($Lab.Stack) failed. $($_.Exception.Message)")
                Write-Warning "Verify $($Lab.Stack) immediately. Cleanup was not confirmed."
            }
        }
        Save-LabReport
    }
    $Lab.Plan.Tools | Group-Object Status | Select-Object @{n='Phase';e={'Toolbox'}}, Name, Count
    if ($Lab.Plan.Snippets.Count) {
        $Lab.Plan.Snippets | Group-Object Status | Select-Object @{n='Phase';e={'Snippets'}}, Name, Count
    }
    if ($Lab.Errors.Count -or 'Failed' -in $Lab.Results.Status) {
        throw "Lab run failed. $($Lab.Errors -join ' ') See $($Lab.Path)/report.json."
    }
}
