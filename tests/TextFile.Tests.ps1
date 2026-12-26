BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
}

Describe 'Editing text in a file' {
    BeforeEach {
        $path = Join-Path $TestDrive 'file,1.txt'
        $original = "café — before`r`n"
        $bytes = [Text.Encoding]::GetEncoding(1252).GetBytes($original)
        [IO.File]::WriteAllBytes($path, $bytes)
    }

    It 'leaves the file untouched when conversion is declined' {
        Mock Read-Host { 'n' }
        Edit-TextInFile $path before after
        Should -Invoke Read-Host -Times 1 -ParameterFilter { $Prompt -match 'windows-1252.*UTF-8' }
        [IO.File]::ReadAllBytes($path) | Should -Be $bytes
        Get-ChildItem $TestDrive -Filter '*.bak' | Should -BeNullOrEmpty
    }

    It 'converts on approval and saves the exact original bytes' {
        Mock Read-Host { 'y' }
        $r = Edit-TextInFile $path before after
        [IO.File]::ReadAllBytes($r.Backup) | Should -Be $bytes
        [IO.File]::ReadAllBytes($path) | Should -Be ([Text.Encoding]::UTF8.GetBytes("café — after`r`n"))
    }

    It 'uses the approved plan exactly once and rejects a changed file' {
        Mock Read-Host { throw 'Unexpected additional prompt' }
        $plan = Get-ToolboxRunPlan Edit-TextInFile @{ Path = $path; Find = 'before'; Replacement = 'after' }
        $plan.Summary | Should -Match 'windows-1252.*UTF-8'
        $bound = $plan.Argument
        $bound.ConvertToUtf8 | Should -BeTrue
        $null = Edit-TextInFile @bound
        { Edit-TextInFile @bound } | Should -Throw '*file changed*'
    }

    It 'respects each UTF BOM and emits valid UTF-8' {
        Mock Read-Host { throw 'Unexpected conversion prompt' }
        foreach ($codec in [Text.Encoding]::UTF8, [Text.Encoding]::Unicode, [Text.Encoding]::BigEndianUnicode,
            [Text.Encoding]::UTF32, [Text.UTF32Encoding]::new($true, $true)) {
            $inputPath = "$TestDrive/$($codec.CodePage).txt"
            [IO.File]::WriteAllText($inputPath, $original, $codec)
            $p = Get-ToolboxRunPlan Edit-TextInFile @{ Path = $inputPath; Find = 'before'; Replacement = 'after' }
            [bool]$p.Argument.ConvertToUtf8 | Should -Be ($codec.CodePage -ne 65001)
            $bound = $p.Argument
            $null = Edit-TextInFile @bound
            $data = [IO.File]::ReadAllBytes($inputPath)
            $expected = [Text.Encoding]::UTF8.GetBytes("café — after`r`n")
            if ($codec.CodePage -eq 65001) { $expected = $codec.GetPreamble() + $expected }
            $data | Should -Be $expected
        }
    }

    It 'lets the caller identify an ambiguous legacy code page explicitly' {
        [IO.File]::WriteAllBytes($path, [Text.Encoding]::GetEncoding(1251).GetBytes('тест before'))
        $null = Edit-TextInFile $path before after -SourceEncoding windows-1251 -ConvertToUtf8
        [IO.File]::ReadAllText($path) | Should -BeExactly 'тест after'
    }

    It 'rejects malformed tagged UTF-8 and NUL-containing files without writing' {
        foreach ($data in [byte[]](239, 187, 191, 255), [byte[]](65, 0, 66)) {
            [IO.File]::WriteAllBytes($path, $data)
            { Edit-TextInFile $path A z -ConvertToUtf8 } | Should -Throw
            [IO.File]::ReadAllBytes($path) | Should -Be $data
        }
    }
}
