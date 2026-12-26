[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares setup variables across test blocks.')]
param()

Describe 'Disposable domain policy safety' {
    BeforeAll {
        # Extract just the guest check. Never load the toolbox or run the guest suite on the test host.
        $file = Join-Path $PSScriptRoot 'azure' 'guest' 'Controllers.ps1'
        $tokens = $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
        if ($errors) { throw $errors[0] }
        $check = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -eq 'Invoke-LabCheck' -and $node.CommandElements[2].Value -eq 'Set-DomainPasswordPolicy'
        }, $true)
        $body = $check.CommandElements[-1].ScriptBlock.GetScriptBlock().ToString()

        # The empty runspace has no Windows modules or cmdlets. All directory calls use this in-memory policy.
        $setup = {
            param($state)
            if (-not $state.Original) { throw 'No simulated directory policy' }
            $PSModuleAutoLoadingPreference = 'None'
            $ErrorActionPreference = 'Stop'
            $controllerPrimary = 'dc.example.invalid'
            $controllerPartition = 'DC=example,DC=invalid'
            function Assert-Lab { param($Condition, $Message) if (-not $Condition) { throw $Message } }
            function Get-ADDomain { @{ DistinguishedName = $controllerPartition; PDCEmulator = $controllerPrimary } }
            function Get-ADDefaultDomainPasswordPolicy { $state.Reads++; $state.Current.Clone() }
            function Set-DomainPasswordPolicy {
                $state.Writes++
                $state.Current = @{}
                throw 'Simulated failure after the write'
            }
            function Set-ADDefaultDomainPasswordPolicy {
                param($Identity, $Server, [pscredential]$Credential, $Confirm, $ErrorAction, [int]$MinPasswordLength, [timespan]$MaxPasswordAge,
                    [timespan]$MinPasswordAge, [int]$PasswordHistoryCount, $LockoutThreshold, $LockoutDuration,
                    $LockoutObservationWindow, $ComplexityEnabled, $ReversibleEncryptionEnabled)
                if ($Server -ne $controllerPrimary -or $Identity -ne $controllerPartition) { throw 'Wrong restore target' }
                $state.Restores++
                foreach ($field in $state.Original.Keys) { $state.Current[$field] = $PSBoundParameters[$field] }
                if ($state.PartialRestore) { $state.Current.LockoutThreshold = 99 }
            }
        }
    }

    BeforeEach {
        $original = @{
            MinPasswordLength = 14; MaxPasswordAge = [timespan]::FromHours(5041); MinPasswordAge = [timespan]::FromHours(15)
            PasswordHistoryCount = 24; LockoutThreshold = 0; LockoutDuration = [timespan]::FromSeconds(1855)
            LockoutObservationWindow = [timespan]::FromSeconds(725); ComplexityEnabled = $true; ReversibleEncryptionEnabled = $false
        }
        $state = @{ Original = $original; Current = $original.Clone(); Reads = 0; Writes = 0; Restores = 0 }
        $session = [Management.Automation.Runspaces.InitialSessionState]::Create()
        $session.LanguageMode = 'FullLanguage'
        $engine = [powershell]::Create($session)
        $null = $engine.AddScript("$setup`n$body").AddArgument($state)
    }

    AfterEach { $engine.Dispose() }

    It 'restores every original field after a failed write and verifies the result' {
        { $engine.Invoke() } | Should -Throw '*Simulated failure after the write*'
        $state.Writes | Should -Be 1
        $state.Restores | Should -Be 1
        $state.Reads | Should -Be 2
        foreach ($field in $original.Keys) { $state.Current[$field] | Should -Be $original[$field] }
    }

    It 'refuses a write when the original policy cannot be fully captured' {
        $state.Current.Remove('LockoutDuration')
        { $engine.Invoke() } | Should -Throw '*Cannot capture the original value of LockoutDuration*'
        $state.Writes | Should -Be 0
        $state.Restores | Should -Be 0
    }

    It 'detects an incomplete restore even when the native setter returned normally' {
        $state.PartialRestore = $true
        { $engine.Invoke() } | Should -Throw '*Failed to restore the original value of LockoutThreshold*'
        $state.Restores | Should -Be 1
    }
}
