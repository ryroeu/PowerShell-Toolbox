<#
.SYNOPSIS
    Refreshes the website catalog and README totals from AdminToolbox.ps1.
.PARAMETER WorkingTree
    Generate from local edits using main for source links. Otherwise pin links to a committed version.
.PARAMETER Check
    Verify metadata, line numbers and counts without writing files.
#>
#Requires -Version 7.4

[CmdletBinding(DefaultParameterSetName = 'Publish')]
param(
    [Parameter(ParameterSetName = 'Publish')]
    [switch]$WorkingTree,

    [Parameter(ParameterSetName = 'Validate')]
    [switch]$Check
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$toolboxPath = Join-Path $root 'AdminToolbox.ps1'
$catalogPath = Join-Path $PSScriptRoot 'catalog.json'
$readmePath = Join-Path $root 'README.md'

if ($Check) {
    $previous = Get-Content -LiteralPath $catalogPath -Raw | ConvertFrom-Json -AsHashtable
    $commit = $previous.commit
    if ($commit -notmatch '^(main|[a-f0-9]{40})$') { throw 'Invalid source revision in catalog.json.' }
}
elseif ($WorkingTree) { $commit = 'main' }
else {
    if (git -C $root status --porcelain -- AdminToolbox.ps1) { throw 'Commit AdminToolbox.ps1 or use -WorkingTree.' }
    $commit = git -C $root log -1 --format=%H -- AdminToolbox.ps1
    if (-not $commit -or $LASTEXITCODE) { throw 'Cannot determine the source revision. Use -WorkingTree for a local build.' }
}

. $toolboxPath
Import-ToolboxDescription
$names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$remoteCount = 0
$tools = foreach ($tool in $script:ToolboxCatalog) {
    if (-not $names.Add($tool.Command)) { throw "Duplicate entry for $($tool.Command)." }
    $function = Get-Command $tool.Command -CommandType Function
    if ($function.ScriptBlock.File -ne $toolboxPath) { throw "$($tool.Command) is missing from AdminToolbox.ps1." }
    if ($function.Parameters.ContainsKey('ComputerName')) { $remoteCount++ }
    if (-not $script:ToolboxDescription[$tool.Command]) { throw "Missing synopsis for $($tool.Command)." }
    if ($tool.Risk -and -not $tool.Warning) { throw "Missing warning for $($tool.Command)." }
    $item = [ordered]@{
        command  = $tool.Command
        title    = $tool.Title
        about    = $script:ToolboxDescription[$tool.Command]
        keywords = $tool.Keywords
        category = $tool.Category
        group    = $tool.Group
        platform = @($tool.Platform)
        risk     = $tool.Risk ?? 'Read'
        warning  = $tool.Warning
        admin    = [bool]$tool.Admin
        module   = @($tool.Module | Where-Object { $_ })
        line     = $function.ScriptBlock.Ast.Extent.StartLineNumber
    }
    if ($tool.Library) { $item.library = @($tool.Library) }
    $item
}

$catalog = [ordered]@{ commit = $commit; tools = @($tools) }
$categories = @($tools.category | Select-Object -Unique)
$readme = Get-Content -LiteralPath $readmePath -Raw
$updated = $readme -replace '\d+ administration tools in \d+ categories', "$($tools.Count) administration tools in $($categories.Count) categories"
$updated = $updated -replace '\d+ Windows tools that may need administrator access', "$(@($tools | Where-Object admin).Count) Windows tools that may need administrator access"
$updated = $updated -replace '\d+ tools can work on other computers', "$remoteCount tools can work on other computers"
foreach ($label in 'Read', 'Change', 'Disruptive', 'Windows', 'Linux', 'macOS') {
    $count = @($tools | Where-Object { $_.risk -eq $label -or $label -in $_.platform }).Count
    $updated = $updated -replace "(?m)^\| $label \| \d+ \|", "| $label | $count |"
}
foreach ($category in $categories) {
    $group = @($tools | Where-Object category -EQ $category)
    $linuxCount = @($group | Where-Object { 'Linux' -in $_.platform }).Count
    $pattern = '(?m)^\| ' + [regex]::Escape($category) + ' \| \d+ \| ([^|]+) \| \d+ \|'
    if ($updated -notmatch $pattern) { throw "Add a row describing $category in the README category table." }
    $updated = $updated -replace $pattern, ("| $category | $($group.Count) | " + '$1' + " | $linuxCount |")
}

if ($Check) {
    if (($previous | ConvertTo-Json -Depth 6 -Compress) -cne ($catalog | ConvertTo-Json -Depth 6 -Compress) -or $readme -cne $updated) {
        throw 'Stale catalog or README. Run ./docs/Update-Catalog.ps1 -WorkingTree.'
    }
    "Verified $($tools.Count) tools."
    return
}

$catalog | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $catalogPath
if ($updated -cne $readme) { Set-Content -LiteralPath $readmePath -Value $updated -NoNewline }
"Updated $($tools.Count) tools."
