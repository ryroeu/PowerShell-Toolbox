# All Azure CLI traffic goes through this function. Do not log request bodies or raw guest output.
function Invoke-LabAz {
    param([string[]]$Arguments, [hashtable]$Body)
    $arguments += '--subscription', $Lab.Subscription, '--only-show-errors', '--output', 'json'
    if ($Body) {
        # @- tells Azure CLI to read stdin. No passwords in files or the az argument list.
        $json = ConvertTo-Json -InputObject $Body -Compress -Depth 15 -EscapeHandling EscapeNonAscii
        $result = $json | & az @arguments 2>$null
    }
    else { $result = & az @arguments 2>$null }
    if ($LASTEXITCODE) { throw "Azure CLI $($arguments[0]) $($arguments[1]) failed (exit $LASTEXITCODE)." }
    if ($result) {
        try { ($result -join [Environment]::NewLine) | ConvertFrom-Json -Depth 40 }
        catch { throw 'Unexpected Azure CLI response.' }
    }
}

function Assert-LabTarget {
    if ($Lab.Id -cnotmatch '^[a-f0-9]{12}$' -or $Lab.Group -cne 'ryroeu' -or $Lab.Stack -cne "tbx-$($Lab.Id)") {
        throw 'Invalid lab target.'
    }
    $account = Invoke-LabAz -Arguments @('account', 'show')
    if ($account.name -cne 'ryroeu' -or $account.id -ne $Lab.Subscription -or $account.state -ne 'Enabled' -or
        $account.environmentName -ne 'AzureCloud') { throw 'The specified subscription must be the enabled ryroeu subscription.' }
    $group = Invoke-LabAz -Arguments @('group', 'show', '--name', $Lab.Group)
    if ($group.id -ne "/subscriptions/$($Lab.Subscription)/resourceGroups/ryroeu") { throw 'Expected the existing ryroeu resource group.' }
}

function Assert-LabStack {
    param([ValidateSet('DC01', 'DC02', 'SRV01')][string]$Machine)
    $base = "/subscriptions/$($Lab.Subscription)/resourceGroups/ryroeu/providers"
    $id = "$base/Microsoft.Resources/deploymentStacks/$($Lab.Stack)"
    $uri = "https://management.azure.com$id" + '?api-version=2025-07-01'
    $stack = Invoke-LabAz -Arguments @('rest', '--method', 'get', '--uri', $uri)
    if ($stack.id -ne $id -or $stack.tags.toolboxLabId -cne $Lab.Id -or $stack.tags.purpose -cne 'PowerShellToolboxTests') {
        throw 'Deployment stack identity or ownership tags do not match.'
    }
    $prefix = $Lab.Stack
    $allowed = @(
        "$base/Microsoft.Network/publicIPAddresses/$prefix-egress"
        "$base/Microsoft.Network/natGateways/$prefix-nat"
        "$base/Microsoft.Network/networkSecurityGroups/$prefix-private"
        "$base/Microsoft.Network/virtualNetworks/$prefix"
        if ($stack.tags.labMode -ceq 'partial') { "$base/Microsoft.Compute/disks/$prefix-offline" }
        foreach ($vm in $Lab.Machines) {
            "$base/Microsoft.Network/networkInterfaces/$prefix-$vm-nic"
            "$base/Microsoft.Compute/virtualMachines/$prefix-$vm"
            "$base/Microsoft.DevTestLab/schedules/shutdown-computevm-$prefix-$vm"
        }
    )
    if ($null -eq $stack.properties.resources -or -not $stack.properties.provisioningState) {
        throw 'Missing deployment stack inventory.'
    }
    foreach ($managed in $stack.properties.resources) {
        if ($managed.id -notin $allowed) { throw 'Unexpected resource in the deployment stack.' }
    }
    if ($Machine) {
        $targetId = "$base/Microsoft.Compute/virtualMachines/$prefix-$Machine"
        $match = @($stack.properties.resources | Where-Object { $_.id -eq $targetId -and $_.status -eq 'managed' })
        if ($match.Count -ne 1) { throw "The deployment stack does not own $Machine." }
    }
    $stack.properties.provisioningState
}

function Test-LabAbsent {
    $stacks = Invoke-LabAz -Arguments @('stack', 'group', 'list', '--resource-group', $Lab.Group,
        '--query', "length([?name=='$($Lab.Stack)'])")
    $resources = Invoke-LabAz -Arguments @('resource', 'list', '--resource-group', $Lab.Group,
        '--query', "length([?contains(name, '$($Lab.Stack)')])")
    return ($null -ne $stacks -and $null -ne $resources -and $stacks -eq 0 -and $resources -eq 0)
}

function Remove-LabStack {
    Assert-LabTarget
    if (Test-LabAbsent) { return }
    $null = Assert-LabStack
    $null = Invoke-LabAz -Arguments @('stack', 'group', 'delete', '--name', $Lab.Stack, '--resource-group', $Lab.Group,
        '--action-on-unmanage', 'deleteResources', '--yes')
    for ($i = 0; $i -lt 12; $i++) {
        if (Test-LabAbsent) { return }
        Start-Sleep -Seconds 10
    }
    throw 'Deployment stack deletion was not verified. Check for remaining lab resources.'
}

function New-LabSecret {
    [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(24)) + 'a7!Z'
}

function New-LabInfrastructure {
    Assert-LabTarget
    if (-not (Test-LabAbsent)) { throw 'Cannot reuse existing resources or a deployment stack.' }
    $quotas = Invoke-LabAz -Arguments @('vm', 'list-usage', '--location', $Lab.Location)
    $needed = @{ cores = 6; standardDav6Family = 6 }
    $mode = 'server'
    if ($Lab.Plan.Partial) {
        $needed.standardDav6Family = 4
        $needed.standardEBSv5Family = 2
        $mode = 'partial'
    }
    foreach ($name in $needed.Keys) {
        $quota = @($quotas | Where-Object { $_.name.value -eq $name })
        if ($quota.Count -ne 1 -or $null -eq $quota[0].currentValue -or
            ($quota[0].limit - $quota[0].currentValue) -lt $needed[$name]) {
            throw "Could not verify $($needed[$name]) available vCPUs in $name in $($Lab.Location)."
        }
    }
    $shutdown = [datetime]::UtcNow.AddHours(23)
    # The partial run leaves disks and networking in place for one full day after setup.
    $expires = if ($Lab.Plan.Partial) { $shutdown.AddHours(25) } else { $shutdown }
    $passwords = @{}
    foreach ($vm in $Lab.Machines) { $passwords[$vm] = New-LabSecret }
    $parameters = @{
        labId = @{ value = $Lab.Id }
        adminName = @{ value = 'laboperator' }
        adminPasswords = @{ value = $passwords }
        shutdownUtc = @{ value = $shutdown.ToString('HHmm') }
        partial = @{ value = [bool]$Lab.Plan.Partial }
    }
    # Record the recovery target before the first write, even if the CLI never receives a response.
    $Lab.Cleanup = 'Pending'
    Save-LabReport
    $Lab.Attempted = $true
    $null = Invoke-LabAz -Arguments @('stack', 'group', 'create', '--name', $Lab.Stack, '--resource-group', $Lab.Group,
        '--template-file', (Join-Path $PSScriptRoot 'main.bicep'), '--parameters', '@-', '--deny-settings-mode', 'none',
        '--action-on-unmanage', 'deleteResources', '--yes', '--tags', "toolboxLabId=$($Lab.Id)",
        'purpose=PowerShellToolboxTests', "labMode=$mode", "expiresUtc=$($expires.ToString('o'))") -Body $parameters
    if ((Assert-LabStack) -ne 'Succeeded') { throw 'Lab deployment did not succeed.' }
}

function Get-LabStatus {
    param([string[]]$Arguments)
    # Retry only polling reads. A lost write response is never permission to repeat a command.
    for ($i = 0; $i -lt 3; $i++) {
        try { return (Invoke-LabAz -Arguments $Arguments) }
        catch {
            if ($i -eq 2) { throw }
            Start-Sleep -Seconds 5
        }
    }
}

function Invoke-LabRemote {
    param(
        [Parameter(Mandatory)][ValidateSet('DC01', 'DC02', 'SRV01')][string]$Machine,
        [ValidatePattern('^[a-zA-Z0-9-]+$')][string]$Step,
        [string]$Script, [hashtable]$Inputs = @{}
    )
    if ((Assert-LabStack -Machine $Machine) -ne 'Succeeded') { throw 'Expected a healthy deployment stack.' }
    Write-Host "[$Machine] $Step"
    $resource = "/subscriptions/$($Lab.Subscription)/resourceGroups/$($Lab.Group)/providers/Microsoft.Compute/virtualMachines/$($Lab.Stack)-$Machine/runCommands/$Step"
    $uri = "https://management.azure.com$resource" + '?api-version=2024-07-01'
    $timeout = if ($Step -in 'PartialImages','PartialStartup','PartialSetup') { 3900 } else { 1500 }
    $properties = @{ source = @{ script = $Script }; timeoutInSeconds = $timeout; asyncExecution = $false }
    if ($Inputs.Count) {
        $properties.protectedParameters = @(foreach ($key in $Inputs.Keys) { @{ name = $key; value = $Inputs[$key] } })
    }
    $null = Invoke-LabAz -Arguments @('rest', '--method', 'put', '--uri', $uri, '--body', '@-') -Body @{
        location = $Lab.Location; properties = $properties
    }
    $deadline = [datetime]::UtcNow.AddSeconds($timeout + 180)
    do {
        $command = Get-LabStatus -Arguments @('rest', '--method', 'get', '--uri', $uri, '--uri-parameters', '$expand=instanceView')
        $view = $command.properties.instanceView
        $finished = $command.properties.provisioningState -eq 'Succeeded' -and $view.executionState -eq 'Succeeded'
        $failed = $command.properties.provisioningState -in 'Failed', 'Canceled' -or
            $view.executionState -in 'Failed', 'Canceled', 'TimedOut'
        if ($failed -or ($finished -and ($null -eq $view.exitCode -or $view.exitCode -ne 0 -or
            [string]$view.output -notmatch '(?m)^LABOK\s*\z'))) {
            # Save the first error message, excluding invocation arguments, stack frames and script source.
            $detail = ([string]$view.error -split '(?m)\r?\n(?:At |\+ |\s*CategoryInfo\s*:)')[0]
            if ($view.output -match '(?m)^LABERROR=([^\r\n]+)') { $detail = $Matches[1] }
            if (-not $detail) { $detail = [string]$command.properties.error.code }
            foreach ($value in $Inputs.Values) {
                if ($value) { $detail = $detail.Replace($value, '[redacted]') }
            }
            $detail = ($detail -replace '[a-fA-F0-9]{28,}\S*', '[redacted]' -replace '\s+', ' ').Trim()
            $detail = $detail.Substring(0, [Math]::Min(500, $detail.Length))
            throw "$Machine failed at $Step ($($view.executionState), exit $($view.exitCode)). $detail"
        }
        if ($finished) {
            return $view.output
        }
        Start-Sleep -Seconds 10
    } while ([datetime]::UtcNow -lt $deadline)
    throw "$Machine timed out at $Step."
}

function Restart-LabMachine {
    param([Parameter(Mandatory)][ValidateSet('DC01', 'DC02', 'SRV01')][string]$Machine)
    if ((Assert-LabStack -Machine $Machine) -ne 'Succeeded') { throw 'Expected a healthy deployment stack.' }
    $null = Invoke-LabAz -Arguments @('vm', 'restart', '--resource-group', $Lab.Group, '--name', "$($Lab.Stack)-$Machine")
    Wait-LabAgent -Machine $Machine
}

function Wait-LabAgent {
    param([Parameter(Mandatory)][ValidateSet('DC01', 'DC02', 'SRV01')][string]$Machine)
    $deadline = [datetime]::UtcNow.AddMinutes(10)
    do {
        Start-Sleep -Seconds 15
        $agent = Get-LabStatus -Arguments @('vm', 'get-instance-view', '--resource-group', $Lab.Group, '--name', "$($Lab.Stack)-$Machine",
            '--query', 'instanceView.vmAgent.statuses[0].code')
        if ($agent -eq 'ProvisioningState/succeeded') { return }
    } while ([datetime]::UtcNow -lt $deadline)
    throw "VM agent did not recover on $Machine."
}

function New-LabBundle {
    param([string[]]$Suites, $Plan)
    $files = @('AdminToolbox', 'Identity', 'Bootstrap', 'Checks', 'Run', 'Worker') + $Suites
    $buffer = [IO.MemoryStream]::new()
    $zip = [IO.Compression.ZipArchive]::new($buffer, 'Create', $true)
    try {
        foreach ($name in $files) {
            $file = if ($name -eq 'AdminToolbox') { "$PSScriptRoot/../../AdminToolbox.ps1" } else { "$PSScriptRoot/guest/$name.ps1" }
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file, "$name.ps1")
        }
        foreach ($item in $Plan.Snippets) {
            if ($item.Coverage -ne 'Planned') { continue }
            $file = Join-Path $Plan.SnippetRoot $item.Command
            $bytes = [IO.File]::ReadAllBytes($file)
            if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ne $item.SHA256) {
                throw "Snippet changed during packaging: $($item.Command)."
            }
            $stream = $zip.CreateEntry("snippets/$($item.Command)").Open()
            try { $stream.Write($bytes, 0, $bytes.Length) }
            finally { $stream.Dispose() }
        }
    }
    finally { $zip.Dispose() }
    $bytes = $buffer.ToArray()
    $buffer.Dispose()
    [pscustomobject]@{
        Data = [Convert]::ToBase64String($bytes)
        Hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    }
}

function Send-LabBundle {
    param([string]$Machine, $Bundle)
    # Keep individual extension settings small. A missing or reordered part fails the hash check.
    $identity = Get-Content -LiteralPath "$PSScriptRoot/guest/Identity.ps1" -Raw
    $header = @'
$ErrorActionPreference = 'Stop'
$LabId = '{0}'
$SubscriptionId = '{1}'
$machine = '{2}'
$root = 'C:\Program Files\ToolboxLab'
'@ -f $Lab.Id, $Lab.Subscription, $Machine
    $header += [Environment]::NewLine + $identity + [Environment]::NewLine
    $size = 40000
    $parts = [math]::Ceiling($Bundle.Data.Length / $size)
    if ($parts -gt 12) { throw 'The guest bundle exceeds the managed command budget.' }
    for ($i = 0; $i -lt $parts; $i++) {
        $chunk = $Bundle.Data.Substring($i * $size, [Math]::Min($size, $Bundle.Data.Length - $i * $size))
        $scriptText = $header
        if ($i -eq 0) {
            $scriptText += @'
Assert-LabMachine -ComputerName $machine
$null = New-Item -ItemType Directory -Path $root
[IO.File]::WriteAllText("$root\owner.txt", $LabId)
'@
        }
        $scriptText += [Environment]::NewLine + 'Assert-LabGuest -ComputerName $machine' + [Environment]::NewLine
        $scriptText += '[IO.File]::AppendAllText("$root\package.txt", "' + $chunk + '")' + [Environment]::NewLine
        if ($i -eq ($parts - 1)) {
            $scriptText += @'
[IO.File]::WriteAllBytes("$root\package.zip", [Convert]::FromBase64String([IO.File]::ReadAllText("$root\package.txt")))
if ((Get-FileHash "$root\package.zip" -Algorithm SHA256).Hash -ne '__HASH__') { throw 'Bundle checksum mismatch.' }
Expand-Archive -LiteralPath "$root\package.zip" -DestinationPath $root
Remove-Item -LiteralPath "$root\package.zip", "$root\package.txt" -Force
'@.Replace('__HASH__', $Bundle.Hash)
        }
        $scriptText += [Environment]::NewLine + "'LABOK'"
        $null = Invoke-LabRemote -Machine $Machine -Step "package-$i" -Script $scriptText
    }
}

function Invoke-LabPhase {
    param([string]$Machine, [string]$Phase, [string]$Attempt = '')
    $wrapper = Get-Content -LiteralPath "$PSScriptRoot/guest/Agent.ps1" -Raw
    $wrapper = $wrapper.Replace('__ID__', $Lab.Id).Replace('__SUB__', $Lab.Subscription).Replace('__VM__', $Machine).Replace('__PHASE__', $Phase)
    $parameters = @{ Machine = $Machine; Step = "$Phase$Attempt"; Script = $wrapper; Inputs = @{} }
    if ($Phase -in 'Forest', 'Promote') { $parameters.Inputs.Recovery = New-LabSecret }
    if ($Phase -in 'Account', 'Join', 'Promote' -or ($Lab.Suites.Contains($Phase) -and $Phase -notin 'PartialDesktop','PartialUpdate','PartialAging')) {
        $parameters.Inputs.Admin = $Lab.Credential.GetNetworkCredential().Password
    }
    Invoke-LabRemote @parameters
}
