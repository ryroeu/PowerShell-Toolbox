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
            $record.Detail = 'Verified SYSVOL and both controllers after restarting DC02.'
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

function Invoke-LabRun {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The generated one-run secret originates in memory and must be passed to the guest as a protected parameter.')]
    [CmdletBinding()]
    param($Lab)
    $ErrorActionPreference = 'Stop'
    $bundle = New-LabBundle -Suites @($Lab.Suites.Keys)
    $Lab.ToolboxHash = (Get-FileHash "$PSScriptRoot/../../AdminToolbox.ps1" -Algorithm SHA256).Hash
    $Lab.BundleHash = $bundle.Hash
    $Lab.Credential = [pscredential]::new('TOOLBOX\suiteadmin', (ConvertTo-SecureString (New-LabSecret) -AsPlainText -Force))
    $null = New-Item -ItemType Directory -Path $Lab.Path
    Write-Host "Lab stack $($Lab.Stack) in ryroeu. Results in $($Lab.Path)"
    Save-LabReport
    try {
        New-LabInfrastructure
        foreach ($vm in $Lab.Machines) {
            Send-LabBundle -Machine $vm -Bundle $bundle
            $null = Invoke-LabPhase -Machine $vm -Phase Prepare
        }
        $null = Invoke-LabPhase -Machine DC01 -Phase Forest
        Restart-LabMachine -Machine DC01
        $null = Invoke-LabPhase -Machine DC01 -Phase Account
        foreach ($vm in 'DC02', 'SRV01') { Invoke-LabSetupCheck -Machine $vm -Phase Join }
        Invoke-LabSetupCheck -Machine DC02 -Phase Promote

        foreach ($suite in $Lab.Suites.Keys) {
            $vm = $Lab.Suites[$suite]
            try {
                $outputText = Invoke-LabPhase -Machine $vm -Phase $suite
                $packet = Read-LabPacket -OutputText $outputText -Suite $suite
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
    catch { $Lab.Errors.Add($_.Exception.Message) }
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
    $Lab.Plan.Tools | Group-Object Status | Select-Object Name, Count
    if ($Lab.Errors.Count -or 'Failed' -in $Lab.Results.Status) {
        throw "Lab run failed. $($Lab.Errors -join ' ') See $($Lab.Path)/report.json."
    }
}
