Describe 'Windows toolbox forms' -Skip:(-not $IsWindows) {
    BeforeAll {
        $root = Split-Path -Parent $PSScriptRoot
        $source = Get-Content -LiteralPath (Join-Path $root 'AdminToolboxApp.ps1') -Raw
        $pathExpression = 'Join-Path $PSScriptRoot ''AdminToolbox.ps1'''
        $showDialog = '$null = $Window.ShowDialog()'
        if (-not $source.Contains($pathExpression) -or -not $source.Contains($showDialog)) {
            throw 'The app startup changed. Update the smoke test before loading the window.'
        }

        # Exercise the real XAML, controls and event handlers in the app's own scope. Never
        # display a modal window or dispatch a command, even if a confirmation regresses.
        $probe = {
            $script:DispatchCount = 0
            function Start-AppTool {
                param($Argument, [switch]$Prepare)
                if ($script:Tool.Command -eq 'Stop-AzureVMByTag') {
                    if ($Prepare) { Show-AppConfirmation -Argument $Argument -Summary 'lab/target' }
                    elseif (-not $Argument.Execute) { $script:PreviewedTag = $Argument.Tag }
                    else { $script:DispatchCount++ }
                    return
                }
                if ($Prepare -and $script:Tool.Command -eq 'Remove-ExpiredCertificate') {
                    $script:PreparedArgument = $Argument
                    Show-AppCertificateReview $script:TestPlan
                    return
                }
                $script:DispatchCount++
            }
            function Complete-CertificateRemovalPlan {
                [CmdletBinding()]
                param($Plan, [int[]]$Number)
                [pscustomobject]@{
                    Argument = @{ Path = $Plan.Argument.Path; Selected = $Number }
                    Summary = "Selected $($Number -join ',')"
                }
            }
            function Test-ToolboxAdministrator { $false }
            Import-AppTool
            function Get-SmokeInput {
                param([string]$Name)
                $entry = $script:Inputs | Where-Object { $_.Parameter.Name -eq $Name }
                if (-not $entry) { throw "Missing $Name input on $($script:Tool.Command)." }
                $entry
            }
            function Invoke-SmokeClick {
                param($Button)
                $Button.RaiseEvent([System.Windows.RoutedEventArgs]::new([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))
            }

            $observations = [ordered]@{}
            $observations.Categories = $ui.CategoryList.ItemsSource.Name
            $observations.SelectedCategory = $ui.CategoryList.SelectedItem.Name
            $observations.CategoryTitles = $ui.ToolList.Items.Title
            $ui.CategoryList.SelectedIndex = 0
            $observations.AllHeadings = $ui.ToolList.Items.Groups.Name
            $observations.AllFirstTitles = $ui.ToolList.Items.Groups[0].Items.Title
            $ui.SearchBox.Text = $observations.SelectedCategory
            $observations.SearchFirstTitles = $ui.ToolList.Items.Groups[0].Items.Title
            $ui.CategoryList.SelectedIndex = 1
            $null = $script:Loading.Shell.EndInvoke($script:Loading.Handle)
            $script:Loading.Shell.Dispose()
            $script:Loading = $null
            $worker = [powershell]::Create()
            try {
                $worker.Runspace = $script:Runspace
                $observations.WorkerPath = $worker.AddScript('(Get-Location).Path').Invoke()[0]
            }
            finally { $worker.Dispose() }

            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Sync-AzureStorageDirectory')
            $observations.AzureSourcePicker = Get-AppPathKind (Get-SmokeInput Source).Parameter
            $observations.AzureDelete = (Get-SmokeInput Delete).Control.IsChecked
            $vmTool = $script:Tools | Where-Object Command -EQ 'Stop-AzureVMByTag'
            $vmTool.State = 'Ready' # The worker above is a stand-in even when Az is installed.
            Show-AppTool $vmTool
            (Get-SmokeInput Tag).Control.Text = 'Environment=Lab'
            Invoke-SmokeClick $ui.RunButton
            $observations.AzurePreview = $script:PreviewedTag -eq 'Environment=Lab' -and $ui.ConfirmPanel.Visibility -eq 'Collapsed'
            (Get-SmokeInput Execute).Control.IsChecked = $true
            Invoke-SmokeClick $ui.RunButton
            $observations.AzureConfirmation = $ui.ConfirmPanel.Visibility -eq 'Visible' -and $ui.ConfirmText.Text -match 'lab/target' -and
                -not $ui.ConfirmButton.IsEnabled -and $ui.CommandText.Text -match '-Execute'
            Invoke-SmokeClick $ui.CancelButton

            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Update-DirectorySchema')
            $choices = (Get-SmokeInput Stage).Control.Children
            $observations.Stages = ($choices | Where-Object IsChecked).Content -join ','
            $observations.StagePreview = $ui.CommandText.Text

            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Clear-ComputerCache')
            $items = Get-SmokeInput Item
            $observations.Items = ($items.Control.Children | Where-Object IsChecked).Content -join ','
            foreach ($box in $items.Control.Children) { $box.IsChecked = $false }
            Invoke-SmokeClick $ui.RunButton
            $observations.EmptyError = $items.ErrorText.Text
            $observations.EmptyBlocked = $null -eq $script:PendingArgument -and $ui.ConfirmPanel.Visibility -eq 'Collapsed'

            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Join-ComputerToDomain')
            $observations.DomainCredential = [string](Get-SmokeInput CurrentDomainCredential).Panel.Visibility
            $observations.LocalCredential = [string](Get-SmokeInput LocalCredential).Panel.Visibility
            (Get-SmokeInput ComputerName).Control.Text = 'remote.invalid'
            $observations.RemoteCredential = [string](Get-SmokeInput LocalCredential).Panel.Visibility
            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Join-ComputerToWorkgroup')
            $observations.WorkgroupCredential = [string](Get-SmokeInput Credential).Panel.Visibility

            Show-AppTool ($script:Tools | Where-Object Command -EQ 'New-DirectoryUser')
            $observations.PasswordControl = (Get-SmokeInput NewPassword).Control.GetType().Name
            $observations.EnableByDefault = (Get-SmokeInput Enable).Control.IsChecked
            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Remove-DepartedUser')
            $observations.MembershipPicker = Get-AppPathKind (Get-SmokeInput MembershipBackupPath).Parameter
            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Backup-GroupPolicy')
            $observations.PolicyPicker = Get-AppPathKind (Get-SmokeInput DestinationPath).Parameter
            Show-AppTool ($script:Tools | Where-Object Command -EQ 'New-VirtualMachine')
            $observations.TemplatePicker = Get-AppPathKind (Get-SmokeInput TemplateVhdPath).Parameter
            $observations.Role = (Get-SmokeInput Role).Control.SelectedItem
            $observations.DiskDefault = (Get-SmokeInput DiskSizeGB).Control.Text

            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Set-TimeSource')
            $observations.TimeRunEnabled = $ui.RunButton.IsEnabled
            $observations.TimeRunLabel = $ui.RunButton.Content
            $region = (Get-SmokeInput Location).Control
            $provider = Get-SmokeInput Provider
            $custom = Get-SmokeInput TimeServer
            $observations.NoTimeDefault = $null -eq $region.SelectedItem -and $provider.Panel.Visibility -eq 'Collapsed' -and $custom.Panel.Visibility -eq 'Collapsed'
            $region.SelectedItem = 'North America'
            $provider.Control.SelectedItem = 'United States (NIST)'
            $observations.NistPreview = $ui.CommandText.Text
            $region.SelectedItem = 'Europe'
            $observations.ProviderChanged = $provider.Panel.Visibility -eq 'Visible' -and $null -eq $provider.Control.SelectedItem -and
                $provider.Control.Items.Contains('Germany (PTB)') -and -not $provider.Control.Items.Contains('United States (NIST)')
            $provider.Control.SelectedItem = 'Germany (PTB)'
            Invoke-SmokeClick $ui.RunButton
            $observations.TimeConfirmation = $ui.ConfirmText.Text
            Invoke-SmokeClick $ui.CancelButton
            $region.SelectedItem = 'Custom'
            $custom.Control.Text = 'time.example.org'
            $observations.CustomVisible = $custom.Panel.Visibility -eq 'Visible' -and $provider.Panel.Visibility -eq 'Collapsed'
            $observations.CustomPreview = $ui.CommandText.Text
            $region.SelectedItem = 'Asia'
            $observations.HiddenServer = $ui.CommandText.Text

            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Remove-ExpiredCertificate')
            $observations.CertificateDefault = (Get-SmokeInput Path).Control.Text
            $observations.CertificateBackupPicker = Get-AppPathKind (Get-SmokeInput BackupFolder).Parameter
            (Get-SmokeInput Path).Control.Text = ''
            $script:TestPlan = [pscustomobject]@{
                Argument = @{ Path = @('Cert:\CurrentUser\My') }
                Summary = 'Test scan'
                Candidates = @()
            }
            Invoke-SmokeClick $ui.RunButton
            $observations.EmptyScan = $null -ne $script:PreparedArgument -and $ui.CertificateHeading.Text -match 'No expired' -and
                -not $ui.ReviewButton.IsEnabled -and -not $ui.SelectAllCertificatesButton.IsEnabled -and $null -eq $script:PendingArgument
            Invoke-SmokeClick $ui.BackButton
            $script:TestPlan.Candidates = @(
                [pscustomobject]@{ Number = 1; Display = '1. Protected'; CanDelete = $false }
                [pscustomobject]@{ Number = 2; Display = '2. Test'; CanDelete = $true }
                [pscustomobject]@{ Number = 3; Display = '3. Other'; CanDelete = $true }
            )
            Invoke-SmokeClick $ui.RunButton
            $boxes = $ui.CertificateChoices.Children
            $observations.CertificateReview = $boxes.Count -eq 3 -and -not $boxes[0].IsEnabled -and $boxes[1].IsEnabled -and
                $true -notin $boxes.IsChecked -and -not $ui.ReviewButton.IsEnabled -and $ui.FormScroll.Visibility -eq 'Collapsed'
            Invoke-SmokeClick $ui.SelectAllCertificatesButton
            $observations.CertificateAll = $ui.SelectAllCertificatesButton.IsEnabled -and $ui.SelectAllCertificatesButton.Content -eq 'Select all eligible (2)' -and
                -not $boxes[0].IsChecked -and $boxes[1].IsChecked -and $boxes[2].IsChecked -and $ui.ReviewButton.IsEnabled -and $null -eq $script:PendingArgument
            Invoke-SmokeClick $ui.BackButton
            $observations.ScanCancelled = $null -eq $script:CertificatePlan -and $boxes.Count -eq 0 -and $ui.FormScroll.Visibility -eq 'Visible'
            Invoke-SmokeClick $ui.RunButton
            $boxes[1].IsChecked = $true
            $boxes[1].IsChecked = $false
            $observations.ClearedSelection = -not $ui.ReviewButton.IsEnabled
            Invoke-SmokeClick $ui.SelectAllCertificatesButton
            $boxes[2].IsChecked = $false
            $observations.ReviewEnabled = $ui.ReviewButton.IsEnabled
            Invoke-SmokeClick $ui.ReviewButton
            $observations.CertificatePending = $script:PendingArgument.Selected -join ','
            $observations.CertificateConfirmation = $ui.ConfirmPanel.Visibility -eq 'Visible' -and $ui.ConfirmText.Text -match 'Selected 2' -and
                -not $ui.ConfirmButton.IsEnabled -and $null -eq $script:CertificatePlan
            $ui.ConfirmWord.Text = 'RUN'
            $observations.CertificateConfirmed = $ui.ConfirmButton.IsEnabled
            Invoke-SmokeClick $ui.CancelButton
            $observations.CertificateCancelled = $null -eq $script:PendingArgument -and $ui.CommandText.Text -notmatch 'Selected'

            Invoke-SmokeClick $ui.RunButton
            $boxes[1].IsChecked = $true
            Show-AppTool ($script:Tools | Where-Object Command -EQ 'Restart-RemoteComputer')
            $observations.SelectionDiscarded = $null -eq $script:CertificatePlan -and $boxes.Count -eq 0 -and $ui.CertificateReview.Visibility -eq 'Collapsed'
            'first.invalid' | Set-Content -LiteralPath 'targets.txt'
            (Get-SmokeInput ComputerName).Control.Text = '@targets.txt'
            $observations.Before = $ui.CommandText.Text
            'second.invalid' | Set-Content -LiteralPath 'targets.txt'
            Invoke-SmokeClick $ui.RunButton
            $observations.After = $ui.CommandText.Text
            $observations.AwaitingRun = $ui.ConfirmPanel.Visibility -eq 'Visible' -and -not $ui.ConfirmButton.IsEnabled -and -not $ui.Form.IsEnabled
            'third.invalid' | Set-Content -LiteralPath 'targets.txt'
            $ui.ConfirmWord.Text = 'RUN'
            $observations.ConfirmEnabled = $ui.ConfirmButton.IsEnabled
            $observations.Pending = $script:PendingArgument.ComputerName -join ','
            Invoke-SmokeClick $ui.CancelButton
            $observations.Cancelled = $null -eq $script:PendingArgument -and $ui.Form.IsEnabled
            $observations.Dispatched = $script:DispatchCount
            $Window.Close()
            [pscustomobject]$observations
        }

        $source = $source.Replace($pathExpression, '$SmokeToolboxPath').Replace($showDialog, $probe.ToString())
        $testLocation = (Get-Item -LiteralPath $TestDrive).FullName
        $sta = [runspacefactory]::CreateRunspace()
        $shell = [powershell]::Create()
        try {
            $sta.ApartmentState = 'STA'
            $sta.ThreadOptions = 'ReuseThread'
            $sta.Open()
            $sta.SessionStateProxy.SetVariable('SmokeToolboxPath', (Join-Path $root 'AdminToolbox.ps1'))
            $shell.Runspace = $sta
            $null = $shell.AddCommand('Set-Location').AddParameter('LiteralPath', $testLocation).AddParameter('ErrorAction', 'Stop').AddStatement()
            $result = $shell.AddScript($source).Invoke()
            if ($shell.HadErrors) { throw ($shell.Streams.Error -join [Environment]::NewLine) }
            $observed = $result[-1]
            if (-not $observed.WorkerPath) { throw 'The Windows app probe returned no worker path.' }
        }
        finally {
            $shell.Dispose()
            $sta.Dispose()
        }
    }

    It 'pins All tools above alphabetical categories and selects the first category' {
        $names = $observed.Categories | Select-Object -Skip 1
        $observed.Categories[0] | Should -Be 'All tools'
        $names | Should -Be ($names | Sort-Object -Unique)
        $observed.SelectedCategory | Should -Be $names[0]
    }

    It 'keeps titles alphabetical across subgroups in a category, All tools and search' {
        $observed.CategoryTitles | Should -Be ($observed.CategoryTitles | Sort-Object -Culture en-US)
        $observed.AllHeadings | Should -Be ($observed.Categories | Select-Object -Skip 1)
        $observed.AllFirstTitles | Should -Be $observed.CategoryTitles
        $observed.SearchFirstTitles | Should -Be $observed.CategoryTitles
    }

    It 'starts the worker in the same directory as the form' {
        $observed.WorkerPath | Should -Be $testLocation
    }

    It 'offers the Azure folder picker and requires review only when execution is selected' {
        $observed.Categories | Should -Contain 'Azure'
        $observed.AzureSourcePicker | Should -Be 'Folder'
        $observed.AzureDelete | Should -BeFalse
        $observed.AzurePreview | Should -BeTrue
        $observed.AzureConfirmation | Should -BeTrue
    }

    It 'filters time providers by region and excludes hidden time source inputs' {
        $observed.TimeRunEnabled | Should -BeTrue
        $observed.TimeRunLabel | Should -Be 'Run as administrator'
        $observed.NoTimeDefault | Should -BeTrue
        $observed.NistPreview | Should -Match 'United States \(NIST\)'
        $observed.ProviderChanged | Should -BeTrue
        $observed.TimeConfirmation | Should -Match 'ptbtime1\.ptb\.de'
        $observed.CustomVisible | Should -BeTrue
        $observed.CustomPreview | Should -Match 'time\.example\.org'
        $observed.CustomPreview | Should -Not -Match 'Provider'
        $observed.HiddenServer | Should -Not -Match 'TimeServer'
    }

    It 'preselects the effective list defaults and includes them in the command' {
        $observed.Stages | Should -Be 'Forest,Domain'
        $observed.StagePreview | Should -Match "-Stage 'Forest', 'Domain'"
        $observed.Items | Should -Be 'WindowsTemp'
    }

    It 'scans the personal store by default and offers no deletion for an empty scan' {
        $observed.CertificateDefault | Should -Be 'Cert:\CurrentUser\My'
        $observed.CertificateBackupPicker | Should -Be 'Folder'
        $observed.EmptyScan | Should -BeTrue
    }

    It 'reviews only selected certificates and clears the review when cancelled' {
        $observed.CertificateReview | Should -BeTrue
        $observed.CertificateAll | Should -BeTrue
        $observed.ScanCancelled | Should -BeTrue
        $observed.ClearedSelection | Should -BeTrue
        $observed.ReviewEnabled | Should -BeTrue
        $observed.CertificatePending | Should -Be '2'
        $observed.CertificateConfirmation | Should -BeTrue
        $observed.CertificateConfirmed | Should -BeTrue
        $observed.CertificateCancelled | Should -BeTrue
        $observed.SelectionDiscarded | Should -BeTrue
    }

    It 'rejects clearing every selection when omission would reactivate a default' {
        $observed.EmptyError | Should -Match 'Choose at least one item'
        $observed.EmptyBlocked | Should -BeTrue
    }

    It 'leaves domain credentials available locally and shows transport credentials only for remote targets' {
        $observed.DomainCredential | Should -Be 'Visible'
        $observed.WorkgroupCredential | Should -Be 'Visible'
        $observed.LocalCredential | Should -Be 'Collapsed'
        $observed.RemoteCredential | Should -Be 'Visible'
    }

    It 'refreshes changed file targets on Run and freezes the exact confirmed list' {
        $observed.Before | Should -Match 'first\.invalid'
        $observed.After | Should -Not -Match 'first\.invalid'
        $observed.After | Should -Match 'second\.invalid'
        $observed.Pending | Should -Be 'second.invalid'
    }

    It 'keeps new accounts disabled and distinguishes new backups from source images' {
        $observed.PasswordControl | Should -Be 'PasswordBox'
        $observed.EnableByDefault | Should -BeFalse
        $observed.MembershipPicker | Should -Be 'NewCsv'
        $observed.PolicyPicker | Should -Be 'Folder'
        $observed.TemplatePicker | Should -Be 'File'
        $observed.Role | Should -Be 'Custom'
        $observed.DiskDefault | Should -BeNullOrEmpty
    }

    It 'waits for confirmation and never dispatches when cancelled, even after typing RUN' {
        $observed.AwaitingRun | Should -BeTrue
        $observed.ConfirmEnabled | Should -BeTrue
        $observed.Cancelled | Should -BeTrue
        $observed.Dispatched | Should -Be 0
    }
}
