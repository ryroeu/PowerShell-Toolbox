function Get-LabPlan {
    param([string]$SnippetRoot, [switch]$Partial)
    if ($Partial -and $SnippetRoot) { throw 'Partial tests and standalone snippets use different lab configurations.' }
    $root = "$PSScriptRoot/../.."
    $tools = (Get-Content -LiteralPath "$root/docs/catalog.json" -Raw | ConvertFrom-Json).tools
    $history = (Get-Content -LiteralPath "$root/docs/status.json" -Raw | ConvertFrom-Json).functions
    $suites = [ordered]@{
        Controllers = 'DC01'; Directory = 'DC01'; Member = 'SRV01'
        Network = 'SRV01'; Certificates = 'SRV01'; Audits = 'DC01'
        DirectoryReports = 'DC01'; DirectoryExtensions = 'DC01'; HyperV = 'SRV01'
    }
    $snippets = @()
    if ($Partial) {
        # DC02 remains a second member server for the private VPN endpoint.
        $suites = [ordered]@{
            PartialDesktop = 'SRV01'; PartialMember = 'SRV01'; PartialDirectory = 'DC01'; PartialVpn = 'SRV01'
            PartialImages = 'SRV01'; PartialStartup = 'SRV01'; PartialSetup = 'SRV01'
            PartialUpdate = 'SRV01'; PartialMaintenance = 'SRV01'
        }
    }
    if ($SnippetRoot) {
        $SnippetRoot = (Resolve-Path -LiteralPath $SnippetRoot -ErrorAction Stop).ProviderPath
        $snippets = @(Get-SnippetInventory -Root $SnippetRoot)
        # Ordered dictionary. No snippet may execute until the last Toolbox suite is saved.
        $suites['AuditSnippets'] = 'DC01'
        $suites['ADSnippets'] = 'DC01'
        $suites['ServerSnippets'] = 'SRV01'
        $suites['NetworkSnippets'] = 'SRV01'
        $suites['MemberSnippets'] = 'SRV01'
    }
    $cases = [Collections.Generic.List[object]]::new()
    foreach ($vm in 'DC02', 'SRV01') {
        $cases.Add(@{ Suite = 'Join'; Machine = $vm; Command = 'Join-ComputerToDomain'; Planned = $true })
    }
    if (-not $Partial) {
        $cases.Add(@{ Suite = 'Promote'; Machine = 'DC02'; Command = 'Install-DomainController'; Planned = $true })
    }

    else {
        foreach ($command in 'Get-InactiveDirectoryComputer','Remove-StaleDnsRecord') {
            $cases.Add(@{ Suite = 'PartialAging'; Machine = 'DC01'; Command = $command; Planned = $false
                Reason = 'Requires a record older than one day. The disposable lab closes in the same run.' })
        }
    }

    # Parse declarations without loading any guest code. A conditional skip and its check are one case.
    foreach ($name in $suites.Keys) {
        $known = if ($name.EndsWith('Snippets')) { $snippets.Command } else { $tools.command }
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
            if (-not $command -or $command -cnotin $known) { throw "Unknown command '$command' in $name." }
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
        if ($Partial -and -not ($toolCases | Where-Object Suite -ne Join)) { continue }
        $reason = ($toolCases.Reason | Where-Object { $_ }) -join ' | '
        if (-not $toolCases.Count) {
            $reason = switch ($tool.category) {
                'Hyper-V' { 'Outside the nested host checks on SRV01.' }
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
    foreach ($item in $snippets) {
        $check = @($cases | Where-Object Command -EQ $item.Command)
        if ($check.Count -gt 1) { throw "Duplicate snippet $($item.Command)." }
        if ($check.Count) {
            if ($check[0].Planned -ne $item.Approved) { throw "Check approval mismatch for $($item.Command)." }
            $item.Suites = $check[0].Suite
            $item.Coverage = if ($check[0].Planned) { 'Planned' } else { 'Skip' }
            $item.Detail = $check[0].Reason
        }
    }
    if ($Partial -and ($rows.Count -ne 21 -or $rows.Command -match 'WiFi' -or
        @($cases | Where-Object Suite -ne Join).Count -ne 21 -or @($rows | Where-Object Coverage -EQ 'Skip').Count -ne 2)) {
        throw 'Expected exactly 21 distinct non-Wi-Fi checks in the partial plan.'
    }
    [pscustomobject]@{ Suites = $suites; Cases = $cases; Tools = $rows; Snippets = $snippets; SnippetRoot = $SnippetRoot; Partial = [bool]$Partial }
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
    foreach ($tool in ($Lab.Plan.Tools + $Lab.Plan.Snippets)) {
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
        Results = @($Lab.Results | Where-Object Suite -NotLike '*Snippets'); Tools = $Lab.Plan.Tools
    }
    if ($Lab.Plan.Snippets.Count) {
        $evidence = [ordered]@{
            LabId = $Lab.Id; UpdatedUtc = $report.UpdatedUtc; BundleSHA256 = $Lab.BundleHash
            Results = @($Lab.Results | Where-Object Suite -Like '*Snippets')
            Snippets = $Lab.Plan.Snippets
        }
        $evidence | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath "$($Lab.Path)/snippets.json" -Encoding utf8
        $Lab.Plan.Snippets | Export-Csv -LiteralPath "$($Lab.Path)/snippets.csv" -Encoding utf8
    }
    $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath "$($Lab.Path)/report.json" -Encoding utf8
    $Lab.Plan.Tools | Export-Csv -LiteralPath "$($Lab.Path)/coverage.csv" -Encoding utf8
}

function Get-SnippetInventory {
    param([Parameter(Mandatory)][string]$Root)
    $approved = @{}
    foreach ($line in Get-Content -LiteralPath "$PSScriptRoot/snippets.sha256") {
        if ($line -cnotmatch '^([a-f0-9]{64})  ([A-Za-z0-9_-]+/[A-Za-z0-9_-]+\.ps1)$') { throw 'Malformed snippet digest.' }
        $approved.Add($Matches[2], $Matches[1])
    }
    foreach ($file in Get-ChildItem -LiteralPath $Root -File -Filter '*.ps1' -Recurse) {
        $path = [IO.Path]::GetRelativePath($Root, $file.FullName).Replace('\', '/')
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        if ($approved.ContainsKey($path) -and $hash -ne $approved[$path]) {
            throw "$path has changed since review. Check its behavior before updating snippets.sha256."
        }
        $category = $path.Split('/')[0]
        $reason = switch ($category) {
            'HyperV' { 'Requires a separate nested virtualization host.' }
            'Database' { 'No SQL Server instance or backups in this lab.' }
            'DeploymentLicensing' { 'No installation media or license changes on Azure images.' }
            'Networking' { 'Excluded interface changes, external network requests and hardware-specific utilities.' }
            'Security' { 'No changes to security controls or additional audit fixtures in this run.' }
            'SystemConfiguration' { 'Excluded changes to storage, boot, clock and operating system settings.' }
            'UserManagement' { 'No interactive user profiles or local user changes.' }
            'WindowsUpdate' { 'No patch or update service changes during live testing.' }
            'MultiOS' { 'No host discovery, interactive desktop, reboots or system changes.' }
            default { 'Outside Windows Server role and administration testing.' }
        }
        [pscustomobject]@{
            Command = $path; Category = $category; SHA256 = $hash
            Approved = $approved.ContainsKey($path); Coverage = 'Outside'; Suites = ''
            Status = 'NotRun'; Detail = $reason
        }
    }
}
