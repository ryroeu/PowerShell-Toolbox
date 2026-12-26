<#
.SYNOPSIS
    Splits the standalone script into editable sections or rebuilds it from those sections.
.DESCRIPTION
    Expand creates a new working directory. Build validates all sections and rejects a stale
    workspace if the standalone file has changed since the last expand or build.
#>
#Requires -Version 7.4

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Expand', 'Build')]
    [string]$Action,

    [string]$Directory = (Join-Path $PSScriptRoot '..' '.toolbox-src'),

    [string]$ToolboxPath = (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
)

$ErrorActionPreference = 'Stop'
$source = Get-Item -LiteralPath $ToolboxPath
$hash = (Get-FileHash -LiteralPath $source.FullName).Hash
$manifest = Join-Path $Directory 'sections.json'
if ($Action -eq 'Expand') {
    if (Test-Path -LiteralPath $Directory) { throw "Choose a new directory. $Directory already exists." }
    $text = [IO.File]::ReadAllText($source.FullName)
    $sections = $text -csplit '(?m)(?=^#region [1-5]\. )'
    $null = New-Item -ItemType Directory -Path $Directory
    $files = for ($index = 0; $index -lt $sections.Count; $index++) {
        $section = $sections[$index]
        $label = if ($index -eq 0) { 'Header' }
        elseif ($section -match '^#region [1-5]\. (?:Tools: )?([^:\r\n]+)') { $Matches[1] }
        else { throw "Unrecognized section $index." }
        $file = '{0:D2}-{1}.ps1' -f $index, ($label -replace '[^a-zA-Z0-9]+', '-')
        Set-Content -LiteralPath (Join-Path $Directory $file) -Value $section -NoNewline
        $file
    }
    @{ hash = $hash; files = $files } | ConvertTo-Json | Set-Content -LiteralPath $manifest
    return
}

$parts = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
if ($parts.hash -ne $hash) { throw 'The standalone script changed. Merge your edits into a fresh workspace.' }
$text = foreach ($file in $parts.files) {
    if ($file -notmatch '^\d+-[a-zA-Z0-9-]+\.ps1$') { throw "Invalid section name $file." }
    Get-Content -LiteralPath (Join-Path $Directory $file) -Raw
}
$combined = $text -join ''
$errors = $null
$null = [Management.Automation.Language.Parser]::ParseInput($combined, [ref]$null, [ref]$errors)
if ($errors) { throw ($errors -join [Environment]::NewLine) }
if (-not $combined.StartsWith('<#') -or $combined -notmatch '(?m)^function Show-Toolbox \{' -or
    $combined -notmatch '(?m)^\$script:ToolboxCatalog = @\(') { throw 'The assembled toolbox is incomplete.' }
if ([IO.File]::ReadAllText($source.FullName) -cne $combined) {
    Set-Content -LiteralPath $source.FullName -Value $combined -NoNewline
    $parts.hash = (Get-FileHash -LiteralPath $source.FullName).Hash
    $parts | ConvertTo-Json | Set-Content -LiteralPath $manifest
}
