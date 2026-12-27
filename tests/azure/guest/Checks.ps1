# One record per tool in each suite. Never forward raw command output to the host.
function Assert-Lab {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $assertions.Count++
}

function Add-LabResult {
    param([string]$Command, [string]$Status, [string]$Detail)
    if ($LabResults.Command -contains $Command) { throw "Duplicate result for $Command." }
    if ($Detail) {
        $Detail = ($Detail -replace '\s+', ' ').Trim()
        if ($LabCredential) { $Detail = $Detail.Replace($LabCredential.GetNetworkCredential().Password, '[redacted]') }
        $Detail = $Detail.Substring(0, [Math]::Min(240, $Detail.Length))
    }
    $LabResults.Add([pscustomobject]@{ Command = $Command; Status = $Status; Detail = $Detail })
}

function Invoke-LabCheck {
    param([string]$Command, [scriptblock]$Test, [string]$Detail)
    $ErrorActionPreference = 'Stop'
    $assertions = @{ Count = 0 }
    $status = 'Passed'
    try {
        $null = & $Test
        if (-not $assertions.Count) { throw 'Check returned without an assertion.' }
    }
    catch {
        $status = 'Failed'
        $Detail = $_.Exception.Message
    }
    Add-LabResult -Command $Command -Status $status -Detail $Detail
}

function Skip-LabCheck {
    param([string]$Command, [string]$Reason)
    Add-LabResult -Command $Command -Status Skipped -Detail $Reason
}

function ConvertTo-LabPacket {
    param($Report)
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Report -Depth 5 -Compress))
    $buffer = [IO.MemoryStream]::new()
    $gzip = [IO.Compression.GZipStream]::new($buffer, [IO.Compression.CompressionLevel]::Optimal)
    try { $gzip.Write($bytes, 0, $bytes.Length) }
    finally { $gzip.Dispose() }
    [Convert]::ToBase64String($buffer.ToArray())
    $buffer.Dispose()
}

# Snippet suites run in a fresh process without importing any Toolbox functions.
function Invoke-SnippetFile {
    param([Parameter(Mandatory)][string]$Path, [hashtable]$Parameters = @{})
    if ($Path -cne $Command -or $Path -cnotmatch '^[A-Za-z0-9_-]+/[A-Za-z0-9_-]+\.ps1$') {
        throw 'Only the current reviewed snippet may be called.'
    }
    $file = Join-Path "$PSScriptRoot/snippets" $Path
    $global:LASTEXITCODE = 0
    & $file @Parameters
    if (-not $? -or $LASTEXITCODE -ne 0) { throw "$Path failed with exit code $LASTEXITCODE." }
}
