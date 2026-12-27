#Requires -Version 7.4
<#
.SYNOPSIS
    Lists planned coverage offline. Only -Run creates a billable disposable Windows Server lab.
.DESCRIPTION
    See README.md for requirements and the guarded cleanup command. Never dot-source this entry point.
#>
[CmdletBinding(DefaultParameterSetName = 'Plan')]
param(
    [Parameter(ParameterSetName = 'Plan')][switch]$List,
    [Parameter(ParameterSetName = 'Plan')]
    [Parameter(ParameterSetName = 'Run')][switch]$Partial,
    [Parameter(ParameterSetName = 'Plan')]
    [Parameter(ParameterSetName = 'Run')][string]$SnippetRoot,
    [Parameter(Mandatory, ParameterSetName = 'Run')][switch]$Run,
    [Parameter(Mandatory, ParameterSetName = 'Remove')][ValidatePattern('^[0-9a-f]{12}$')][string]$RemoveLabId,
    [Parameter(Mandatory, ParameterSetName = 'Run')]
    [Parameter(Mandatory, ParameterSetName = 'Remove')][guid]$SubscriptionId
)

if ($MyInvocation.InvocationName -eq '.') { throw 'Invoke this script with the call operator.' }
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Plan.ps1"
. "$PSScriptRoot/Runner.ps1"
. "$PSScriptRoot/Transport.ps1"

if ($PSCmdlet.ParameterSetName -eq 'Plan') {
    $plan = Get-LabPlan -SnippetRoot $SnippetRoot -Partial:$Partial
    if ($List) {
        if ($SnippetRoot) { return $plan.Snippets }
        return $plan.Tools
    }
    Write-Host 'Offline plan only. No Azure operations.'
    if ($Partial) { Write-Host 'Partial tests only. The lab closes in the same run. Two checks need older records and will be skipped.' }
    Write-Host 'ryroeu / ryroeu | Germany West Central | DC01, DC02, SRV01 | Windows Server 2025 | toolbox.test'
    $plan.Tools | Group-Object Coverage | Select-Object @{n='Phase';e={'Toolbox'}}, Name, Count
    if ($SnippetRoot) { $plan.Snippets | Group-Object Coverage | Select-Object @{n='Phase';e={'Snippets'}}, Name, Count }
    return
}
if ($SubscriptionId -eq [guid]::Empty) { throw 'Specify a valid subscription ID.' }
if ($PSCmdlet.ParameterSetName -eq 'Remove') {
    $Lab = New-LabContext -Id $RemoveLabId -Subscription $SubscriptionId
    Remove-LabStack
    Write-Host "Verified deletion of $($Lab.Stack)."
    return
}
if (-not $Run) { throw 'Live deployment requires -Run.' }
$id = [guid]::NewGuid().ToString('N').Substring(0, 12)
Invoke-LabRun -ParallelSetup -Lab (New-LabContext -Id $id -Subscription $SubscriptionId -Plan (Get-LabPlan -SnippetRoot $SnippetRoot -Partial:$Partial))
