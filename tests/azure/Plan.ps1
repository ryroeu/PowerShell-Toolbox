function Get-LabPlan {
    $root = "$PSScriptRoot/../.."
    $tools = (Get-Content -LiteralPath "$root/docs/catalog.json" -Raw | ConvertFrom-Json).tools
    $history = (Get-Content -LiteralPath "$root/docs/status.json" -Raw | ConvertFrom-Json).functions
    $suites = [ordered]@{
        Controllers = 'DC01'; Directory = 'DC01'; Member = 'SRV01'
        Network = 'SRV01'; Certificates = 'SRV01'; Audits = 'DC01'
    }
    $cases = [Collections.Generic.List[object]]::new()
    foreach ($vm in 'DC02', 'SRV01') {
        $cases.Add(@{ Suite = 'Join'; Machine = $vm; Command = 'Join-ComputerToDomain'; Planned = $true })
    }
    $cases.Add(@{ Suite = 'Promote'; Machine = 'DC02'; Command = 'Install-DomainController'; Planned = $true })

    # Parse declarations without loading any guest code. A conditional skip and its check are one case.
    foreach ($name in $suites.Keys) {
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot/guest/$name.ps1", [ref]$null, [ref]$errors)
        if ($errors) { throw $errors[0] }
        $declarations = $ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -in 'Invoke-LabCheck', 'Skip-LabCheck'
        }, $true)
        $checks = [ordered]@{}
        foreach ($call in $declarations) {
            $active = $call.GetCommandName() -eq 'Invoke-LabCheck'
            $command = $call.CommandElements[2].Value
            if (-not $active -and -not $command) { continue } # Loop over dependent checks.
            if (-not $command -or $command -notin $tools.command) { throw "Unknown command '$command' in $name." }
            if ($active -and $checks[$command].Planned) { throw "Duplicate check for $command in $name." }
            if ($active -or -not $checks.Contains($command)) {
                $checks[$command] = @{ Suite = $name; Machine = $suites[$name]; Command = $command; Planned = $active
                    Reason = if (-not $active) { $call.CommandElements[4].Value } }
            }
        }
        foreach ($case in $checks.Values) { $cases.Add($case) }
    }
    $rows = foreach ($tool in $tools) {
        $command = $tool.command
        $toolCases = @($cases | Where-Object Command -EQ $command)
        $reason = ($toolCases.Reason | Where-Object { $_ }) -join ' | '
        if (-not $toolCases.Count) {
            $reason = switch ($tool.category) {
                'Hyper-V' { 'Requires a separate nested virtualization host.' }
                'SQL Server' { 'Requires an SQL Server instance with a test database and backup history.' }
                'AD computers' { 'The lab keeps the member joined for the DHCP and certificate roles.' }
                default { 'Outside this Windows Server suite.' }
            }
        }
        $serverTool = $tool.category -like 'AD *' -or
            $tool.category -in 'Hyper-V', 'DNS and DHCP servers', 'Security audits' -or $command -eq 'Request-DomainCertificate'
        [pscustomobject]@{
            Command = $command; Category = $tool.category
            ServerGap = $serverTool -and $command -ne 'Set-AzureCaaRecord' -and $history.$command.status -in 'untested', 'simulated'
            Coverage = if ($toolCases.Planned -contains $true) { 'Planned' } elseif ($toolCases) { 'Skip' } else { 'Outside' }
            Suites = ($toolCases.Suite | Sort-Object -Unique) -join ', '
            Status = 'NotRun'; Detail = $reason
        }
    }
    [pscustomobject]@{ Suites = $suites; Cases = $cases; Tools = $rows }
}

function Read-LabPacket {
    param([string]$OutputText, [string]$Suite)
    $found = [regex]::Matches($OutputText, '(?m)^LABRESULT=([A-Za-z0-9+/=]{1,3700})\r?$')
    if ($found.Count -ne 1) { throw "Expected a single complete result for $Suite." }
    $stream = [IO.MemoryStream]::new([Convert]::FromBase64String($found[0].Groups[1].Value))
    $gzip = [IO.Compression.GZipStream]::new($stream, [IO.Compression.CompressionMode]::Decompress)
    $reader = [IO.StreamReader]::new($gzip)
    try { $packet = $reader.ReadToEnd() | ConvertFrom-Json -Depth 6 }
    finally { $reader.Dispose() }
    if ($packet.LabId -cne $Lab.Id -or $packet.Machine -ne $Lab.Suites[$Suite] -or $packet.Suite -cne $Suite) {
        throw 'Result identity mismatch.'
    }
    $expected = @($Lab.Plan.Cases | Where-Object Suite -EQ $Suite)
    $seen = @{}
    foreach ($row in $packet.Results) {
        $case = $expected | Where-Object Command -EQ $row.Command
        if (-not $case -or $seen.ContainsKey($row.Command) -or $row.Status -cnotin 'Passed', 'Skipped', 'Failed' -or
            (-not $case.Planned -and $row.Status -ne 'Skipped')) { throw "Invalid result in $Suite." }
        $seen[$row.Command] = $true
    }
    if (-not $packet.Error -and $seen.Count -ne $expected.Count) { throw "Incomplete result set in $Suite." }
    $packet
}

function Save-LabReport {
    foreach ($tool in $Lab.Plan.Tools) {
        $records = @($Lab.Results | Where-Object Command -EQ $tool.Command)
        if (-not $records.Count) { continue }
        $expected = @($Lab.Plan.Cases | Where-Object Command -EQ $tool.Command)
        $tool.Status = if ($records.Status -contains 'Failed') { 'Failed' }
            elseif ($records.Count -ne $expected.Count) { 'Incomplete' }
            elseif ($records.Status -contains 'Skipped') { 'Skipped' }
            else { 'Passed' }
        $tool.Detail = ($records.Detail | Where-Object { $_ }) -join ' | '
    }
    # Explicit allowlist prevents credentials and deployment parameters entering the report.
    $report = [ordered]@{
        LabId = $Lab.Id; Subscription = $Lab.Subscription; ResourceGroup = $Lab.Group; Stack = $Lab.Stack; Location = $Lab.Location
        StartedUtc = $Lab.Started; UpdatedUtc = [datetime]::UtcNow
        ToolboxSHA256 = $Lab.ToolboxHash; BundleSHA256 = $Lab.BundleHash
        Cleanup = $Lab.Cleanup; Errors = $Lab.Errors
        Results = $Lab.Results; Tools = $Lab.Plan.Tools
    }
    $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath "$($Lab.Path)/report.json" -Encoding utf8
    $Lab.Plan.Tools | Export-Csv -LiteralPath "$($Lab.Path)/coverage.csv" -Encoding utf8
}
