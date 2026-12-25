<#
.SYNOPSIS
    Rebuilds catalog.json, the list of tools shown on the GitHub Page, from AdminToolbox.ps1.
.DESCRIPTION
    Run this after you commit a change to the tools. Test results are not touched: they live in status.json.
.EXAMPLE
    ./docs/Update-Catalog.ps1
#>

#Requires -Version 7.0

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$toolboxPath = Join-Path $PSScriptRoot '../AdminToolbox.ps1'

# The page links to lines of the last committed version, so the links stay right when the file changes.
if (git -C $PSScriptRoot status --porcelain -- $toolboxPath) { throw 'Commit AdminToolbox.ps1 first.' }
$commit = git -C $PSScriptRoot log -1 --format=%H -- $toolboxPath

. $toolboxPath

$ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $toolboxPath), [ref]$null, [ref]$null)
$line = @{}
foreach ($function in $ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    $line[$function.Name] = $function.Extent.StartLineNumber
}

$tools = foreach ($tool in $script:ToolboxCatalog) {
    [ordered]@{
        command  = $tool.Command
        title    = $tool.Title
        about    = (Get-Help $tool.Command).Synopsis
        category = $tool.Category
        group    = $tool.Group
        platform = @($tool.Platform)
        risk     = $tool.Risk ?? 'Read'
        admin    = [bool]$tool.Admin
        module   = @($tool.Module | Where-Object { $_ })
        line     = $line[$tool.Command]
    }
}

[ordered]@{ commit = $commit; tools = @($tools) } | ConvertTo-Json -Depth 5 |
    Set-Content -LiteralPath (Join-Path $PSScriptRoot 'catalog.json')
"$(@($tools).Count) tools written to catalog.json"
