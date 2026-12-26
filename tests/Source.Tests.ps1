Describe 'Category source workspace' {
    It 'round trips exactly, rebuilds edits and rejects competing changes' {
        $root = Split-Path $PSScriptRoot -Parent
        $sync = Join-Path $root 'scripts/Sync-ToolboxSource.ps1'
        $file = Join-Path $TestDrive 'AdminToolbox.ps1'
        $parts = Join-Path $TestDrive 'sections'
        Copy-Item -LiteralPath (Join-Path $root 'AdminToolbox.ps1') -Destination $file
        $original = (Get-FileHash $file).Hash
        & $sync Expand -Directory $parts -ToolboxPath $file
        $network = (Get-ChildItem -LiteralPath $parts -Filter '*-Networking.ps1').FullName
        $network | Should -Not -BeNullOrEmpty
        & $sync Build -Directory $parts -ToolboxPath $file
        (Get-FileHash $file).Hash | Should -Be $original
        Add-Content -LiteralPath $network -Value '# temporary test line'
        & $sync Build -Directory $parts -ToolboxPath $file
        (Get-Content $file -Raw) | Should -Match 'temporary test line'
        Add-Content -LiteralPath $file -Value '# intervening edit'
        { & $sync Build -Directory $parts -ToolboxPath $file } | Should -Throw '*standalone script changed*'
    }
}
