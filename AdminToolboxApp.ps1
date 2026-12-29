<#
.SYNOPSIS
    Opens the admin toolbox as a Windows app, with a form for each tool and results in a table.
.DESCRIPTION
    Offers every tool in AdminToolbox.ps1, which must be in the same folder. The app reads that file's tool catalog,
    so a tool that is added there appears here without a change to this file.

    Tools run in the background, so the window stays responsive and a tool can be stopped. The app shows the command
    preview and asks before it runs tools marked Change or Disruptive.

    The window follows the light or dark mode of Windows. PowerShell 7.4 and older show the classic Windows look.

    The file has four parts:
      1. Window            the layout, in XAML
      2. Tool list         categories, search and the tools that match
      3. Inputs            builds the form for a tool and reads the values back
      4. Running tools     confirms, runs in the background, and shows and saves the result
.PARAMETER AuditDirectory
    Existing private directory for a JSON Lines log of app runs. Omits arguments, results and error text.
.EXAMPLE
    ./AdminToolboxApp.ps1
#>

#Requires -Version 7.4

[CmdletBinding()]
param([string]$AuditDirectory)

if (-not $IsWindows) { throw 'The app needs Windows. Use AdminToolbox.ps1 on Linux or macOS.' }
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'The app needs a single-threaded session. Start PowerShell without -MTA.' }

$script:ToolboxPath = Join-Path $PSScriptRoot 'AdminToolbox.ps1'
if (-not (Test-Path -LiteralPath $script:ToolboxPath)) { throw "The app needs AdminToolbox.ps1 in the same folder: $PSScriptRoot" }
. $script:ToolboxPath -AuditDirectory $AuditDirectory

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

#region 1. Window

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Admin Toolbox" Width="1320" Height="840" MinWidth="980" MinHeight="600"
        WindowStartupLocation="CenterScreen" UseLayoutRounding="True">
  <Grid Margin="16,12,16,12">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="230" MinWidth="160"/>
      <ColumnDefinition Width="Auto"/>
      <ColumnDefinition Width="330" MinWidth="220"/>
      <ColumnDefinition Width="Auto"/>
      <ColumnDefinition Width="*" MinWidth="380"/>
    </Grid.ColumnDefinitions>

    <DockPanel Grid.ColumnSpan="5" Margin="0,0,0,12">
      <Button x:Name="AdminButton" DockPanel.Dock="Right" Content="Restart as administrator" Padding="12,6" Visibility="Collapsed"/>
      <Grid Width="420" HorizontalAlignment="Left">
        <TextBox x:Name="SearchBox" Padding="10,6" VerticalContentAlignment="Center" AutomationProperties.Name="Search tools"/>
        <TextBlock x:Name="SearchHint" Text="Search all tools (Ctrl+F)" Margin="14,0" VerticalAlignment="Center" IsHitTestVisible="False" Opacity="0.6"/>
      </Grid>
    </DockPanel>

    <ListBox x:Name="CategoryList" Grid.Row="1" BorderThickness="0" Background="Transparent"
             ScrollViewer.HorizontalScrollBarVisibility="Disabled" HorizontalContentAlignment="Stretch" AutomationProperties.Name="Categories">
      <ListBox.ItemTemplate>
        <DataTemplate>
          <DockPanel>
            <TextBlock DockPanel.Dock="Right" Text="{Binding Count}" Opacity="0.6" Margin="8,0,0,0"/>
            <TextBlock Text="{Binding Name}" TextTrimming="CharacterEllipsis"/>
          </DockPanel>
        </DataTemplate>
      </ListBox.ItemTemplate>
    </ListBox>
    <GridSplitter Grid.Row="1" Grid.Column="1" Width="8" HorizontalAlignment="Center" Background="Transparent" Focusable="False"/>

    <ListBox x:Name="ToolList" Grid.Row="1" Grid.Column="2" BorderThickness="0" Background="Transparent"
             ScrollViewer.HorizontalScrollBarVisibility="Disabled" HorizontalContentAlignment="Stretch" AutomationProperties.Name="Tools"
             VirtualizingPanel.IsVirtualizingWhenGrouping="True">
      <ListBox.GroupStyle>
        <GroupStyle>
          <GroupStyle.HeaderTemplate>
            <DataTemplate>
              <TextBlock Text="{Binding Name}" FontWeight="SemiBold" Margin="8,12,8,4" TextWrapping="Wrap"/>
            </DataTemplate>
          </GroupStyle.HeaderTemplate>
        </GroupStyle>
      </ListBox.GroupStyle>
      <ListBox.ItemTemplate>
        <DataTemplate>
          <StackPanel x:Name="Item">
            <DockPanel>
              <TextBlock x:Name="Badge" DockPanel.Dock="Right" FontSize="11" Margin="8,0,0,0" VerticalAlignment="Center"/>
              <TextBlock Text="{Binding Title}" TextWrapping="Wrap"/>
            </DockPanel>
            <TextBlock x:Name="Reason" Text="{Binding Unavailable}" FontSize="11" Visibility="Collapsed" TextWrapping="Wrap"/>
          </StackPanel>
          <DataTemplate.Triggers>
            <DataTrigger Binding="{Binding Risk}" Value="Change">
              <Setter TargetName="Badge" Property="Text" Value="changes"/>
              <Setter TargetName="Badge" Property="Foreground" Value="{DynamicResource SystemFillColorCautionBrush}"/>
            </DataTrigger>
            <DataTrigger Binding="{Binding Risk}" Value="Disruptive">
              <Setter TargetName="Badge" Property="Text" Value="disruptive"/>
              <Setter TargetName="Badge" Property="Foreground" Value="{DynamicResource SystemFillColorCriticalBrush}"/>
            </DataTrigger>
            <DataTrigger Binding="{Binding State}" Value="Unavailable">
              <Setter TargetName="Item" Property="Opacity" Value="0.55"/>
              <Setter TargetName="Reason" Property="Visibility" Value="Visible"/>
            </DataTrigger>
          </DataTemplate.Triggers>
        </DataTemplate>
      </ListBox.ItemTemplate>
    </ListBox>
    <GridSplitter Grid.Row="1" Grid.Column="3" Width="8" HorizontalAlignment="Center" Background="Transparent" Focusable="False"/>

    <Border Grid.Row="1" Grid.Column="4" CornerRadius="8" BorderThickness="1" Padding="20,16"
            Background="{DynamicResource CardBackgroundFillColorDefaultBrush}" BorderBrush="{DynamicResource CardStrokeColorDefaultBrush}">
      <Grid>
        <TextBlock x:Name="EmptyText" Text="Choose a tool to see what it does." HorizontalAlignment="Center" VerticalAlignment="Center" Opacity="0.6"/>
        <Grid x:Name="ToolPanel" Visibility="Collapsed">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition x:Name="FormRow" Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition x:Name="ResultRow" Height="0"/>
          </Grid.RowDefinitions>

          <StackPanel Margin="0,0,0,12">
            <TextBlock x:Name="ToolTitle" FontSize="22" FontWeight="SemiBold" TextWrapping="Wrap"/>
            <TextBlock x:Name="ToolDescription" TextWrapping="Wrap" Margin="0,4,0,0"/>
            <TextBlock x:Name="ToolUnavailable" TextWrapping="Wrap" Margin="0,8,0,0" Visibility="Collapsed"
                       Foreground="{DynamicResource SystemFillColorCautionBrush}"/>
          </StackPanel>

          <ScrollViewer x:Name="FormScroll" Grid.Row="1" VerticalScrollBarVisibility="Auto" Focusable="False">
            <StackPanel x:Name="Form" Margin="0,0,16,0"/>
          </ScrollViewer>
          <ScrollViewer x:Name="CertificateReview" Grid.Row="1" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
            <StackPanel Margin="0,0,16,0">
              <TextBlock x:Name="CertificateHeading" FontWeight="SemiBold" TextWrapping="Wrap"/>
              <TextBlock x:Name="CertificateSummary" TextWrapping="Wrap" Margin="0,6,0,12"/>
              <Button x:Name="SelectAllCertificatesButton" Content="Select all eligible" HorizontalAlignment="Left" Padding="14,6" Margin="0,0,0,8"/>
              <StackPanel x:Name="CertificateChoices"/>
            </StackPanel>
          </ScrollViewer>

          <StackPanel Grid.Row="2" Margin="0,12,0,0">
            <TextBox x:Name="CommandText" IsReadOnly="True" TextWrapping="Wrap" MaxHeight="72" VerticalScrollBarVisibility="Auto"
                     FontFamily="Cascadia Mono, Consolas" FontSize="12" Padding="8,6" AutomationProperties.Name="Command"/>
            <Border x:Name="ConfirmPanel" Visibility="Collapsed" CornerRadius="6" Padding="14,12" Margin="0,10,0,0"
                    BorderThickness="1" BorderBrush="{DynamicResource CardStrokeColorDefaultBrush}">
              <StackPanel>
                <ScrollViewer x:Name="ConfirmScroll" MaxHeight="150" VerticalScrollBarVisibility="Auto">
                  <TextBlock x:Name="ConfirmText" TextWrapping="Wrap"/>
                </ScrollViewer>
                <StackPanel x:Name="ConfirmWordPanel" Orientation="Horizontal" Margin="0,10,0,0">
                  <TextBlock Text="Type RUN to go ahead:" VerticalAlignment="Center" Margin="0,0,10,0"/>
                  <TextBox x:Name="ConfirmWord" Width="100" AutomationProperties.Name="Type RUN to go ahead"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,12,0,0">
                  <Button x:Name="ConfirmButton" Content="Go ahead" Padding="14,6" Margin="0,0,8,0"/>
                  <Button x:Name="CancelButton" Content="Cancel" Padding="14,6"/>
                </StackPanel>
              </StackPanel>
            </Border>
            <StackPanel x:Name="CertificateActions" Visibility="Collapsed" Orientation="Horizontal" Margin="0,10,0,0">
              <Button x:Name="ReviewButton" Content="Review selection" IsEnabled="False" Padding="14,6" Margin="0,0,8,0"/>
              <Button x:Name="BackButton" Content="Back" Padding="14,6"/>
            </StackPanel>
            <DockPanel x:Name="ActionPanel" Margin="0,10,0,0">
              <Button x:Name="RunButton" Content="Run" MinWidth="90" Padding="14,6" Margin="0,0,8,0"/>
              <Button x:Name="StopButton" Content="Stop" MinWidth="90" Padding="14,6" Margin="0,0,8,0" Visibility="Collapsed"/>
              <Button x:Name="CopyButton" Content="Copy command" Padding="14,6" Margin="0,0,8,0"/>
              <Button x:Name="SaveButton" Content="Save result..." Padding="14,6" Margin="0,0,8,0" Visibility="Collapsed"/>
              <TextBlock x:Name="StatusText" VerticalAlignment="Center" Margin="4,0,0,0" TextTrimming="CharacterEllipsis" AutomationProperties.LiveSetting="Polite"/>
            </DockPanel>
            <ProgressBar x:Name="Progress" IsIndeterminate="True" Height="3" Margin="0,10,0,0" Visibility="Collapsed"/>
          </StackPanel>

          <GridSplitter x:Name="ResultSplitter" Grid.Row="3" Height="10" HorizontalAlignment="Stretch" VerticalAlignment="Center"
                        Background="Transparent" Focusable="False" Visibility="Collapsed"/>

          <Grid x:Name="ResultPanel" Grid.Row="4" Visibility="Collapsed">
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition x:Name="TableRow" Height="*"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition x:Name="DetailRow" Height="0"/>
            </Grid.RowDefinitions>
            <ScrollViewer MaxHeight="120" VerticalScrollBarVisibility="Auto" Focusable="False">
              <StackPanel x:Name="Messages" Margin="0,0,16,0"/>
            </ScrollViewer>
            <DataGrid x:Name="ResultGrid" Grid.Row="1" AutoGenerateColumns="False" IsReadOnly="True" SelectionMode="Extended" MaxColumnWidth="420"
                      CanUserAddRows="False" HeadersVisibility="Column" GridLinesVisibility="Horizontal" ClipboardCopyMode="IncludeHeader"
                      EnableRowVirtualization="True" AutomationProperties.Name="Results"/>
            <TextBox x:Name="ResultText" Grid.Row="1" IsReadOnly="True" FontFamily="Cascadia Mono, Consolas" FontSize="12" Visibility="Collapsed"
                     VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" AcceptsReturn="True" VerticalContentAlignment="Top"
                     AutomationProperties.Name="Result text"/>
            <GridSplitter x:Name="DetailSplitter" Grid.Row="2" Height="10" HorizontalAlignment="Stretch" VerticalAlignment="Center"
                          Background="Transparent" Focusable="False" Visibility="Collapsed"/>
            <ScrollViewer x:Name="DetailScroll" Grid.Row="3" VerticalScrollBarVisibility="Auto" Focusable="False">
              <StackPanel x:Name="Detail" Margin="0,0,16,0"/>
            </ScrollViewer>
          </Grid>
        </Grid>
      </Grid>
    </Border>

    <TextBlock x:Name="FooterText" Grid.Row="2" Grid.ColumnSpan="5" Margin="4,10,0,0" FontSize="12" Opacity="0.7"/>
  </Grid>
</Window>
'@

$script:Window = [Windows.Markup.XamlReader]::Parse($xaml)
# Every named element becomes a key, such as $ui.RunButton.
$script:ui = @{}
foreach ($match in [regex]::Matches($xaml, 'x:Name="(\w+)"')) {
    $elementName = $match.Groups[1].Value
    $script:ui[$elementName] = $script:Window.FindName($elementName)
}
# WPF has the Windows 11 look from .NET 9, which came with PowerShell 7.5.
if ($script:Window.PSObject.Properties['ThemeMode']) {
    $script:Window.ThemeMode = [Windows.ThemeMode]::System
    foreach ($button in $script:ui.RunButton, $script:ui.ReviewButton, $script:ui.ConfirmButton) { $button.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'AccentButtonStyle') }
}
# Screen readers announce the name of a list item, which would otherwise be the text of the whole object.
foreach ($list in @{ Control = $script:ui.CategoryList; Path = 'Name' }, @{ Control = $script:ui.ToolList; Path = 'Title' }) {
    $itemStyle = [Windows.Style]::new([Windows.Controls.ListBoxItem], $script:Window.TryFindResource([Windows.Controls.ListBoxItem]))
    $itemStyle.Setters.Add([Windows.Setter]::new([Windows.Automation.AutomationProperties]::NameProperty, [Windows.Data.Binding]::new($list.Path)))
    $list.Control.ItemContainerStyle = $itemStyle
}

function Set-AppVisible {
    param([object[]]$Element, [bool]$Visible)

    foreach ($item in $Element) { $item.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' } }
}

function New-AppText {
    param([string]$Text, [string]$BrushKey, [double]$Size, [string]$Margin = '0', [double]$Opacity = 1, [switch]$Bold)

    $block = [Windows.Controls.TextBlock]@{ Text = $Text; TextWrapping = 'Wrap'; Margin = $Margin; Opacity = $Opacity }
    if ($Size) { $block.FontSize = $Size }
    if ($Bold) { $block.FontWeight = 'SemiBold' }
    if ($BrushKey) { $block.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $BrushKey) }
    $block
}

#endregion

#region 2. Tool list

$script:AllCategory = 'All tools'
$script:Category = $null
$script:Tool = $null
$script:IsUpdatingList = $false

function Update-AppToolList {
    # Shows the tools that match the search, or those of the chosen category when nothing is typed.
    $search = $script:ui.SearchBox.Text.Trim()
    $isWide = $search -or $script:Category -eq $script:AllCategory
    $shown = @(if ($search) { Find-ToolboxTool -Tool $script:Tools -Text $search }
        elseif ($isWide) { $script:Tools }
        else { $script:Tools | Where-Object Category -EQ $script:Category })

    $view = [Windows.Data.ListCollectionView]::new([Collections.ArrayList]$shown)
    if ($isWide) { $view.GroupDescriptions.Add([Windows.Data.PropertyGroupDescription]::new('Category')) }
    $script:IsUpdatingList = $true
    # A search covers every category, so none is marked while there is one.
    $script:ui.CategoryList.SelectedItem = if (-not $search) { $script:ui.CategoryList.ItemsSource | Where-Object Name -EQ $script:Category }
    $script:ui.ToolList.ItemsSource = $view
    $script:ui.ToolList.SelectedItem = $shown | Where-Object { $_.Command -eq $script:Tool.Command } | Select-Object -First 1
    $script:IsUpdatingList = $false

    $ready = @($script:Tools | Where-Object State -EQ 'Ready').Count
    $role = if (Test-ToolboxAdministrator) { 'administrator' } else { 'standard user' }
    $found = if ($search) { "$($shown.Count) found for '$search'.  " }
    $script:ui.FooterText.Text = "$found$ready of $($script:Tools.Count) tools work in this session.  $([Environment]::MachineName), $role"
}

function Import-AppTool {
    # Reads the catalog. Runs again after a tool changes something, because that can make other tools available.
    $script:Tools = @(Get-ToolboxTool | Select-Object *, @{ Name = 'State'; Expression = { if ($_.Unavailable) { 'Unavailable' } else { 'Ready' } } })
    if (-not $script:ui.CategoryList.ItemsSource) {
        $script:ui.CategoryList.ItemsSource = @(
            [pscustomobject]@{ Name = $script:AllCategory; Count = $script:Tools.Count }
            $script:Tools | Group-Object Category -NoElement | Select-Object Name, Count
        )
        $script:Category = $script:Tools[0].Category
    }
    Update-AppToolList
}

#endregion

#region 3. Inputs

function Get-AppPathKind {
    # Decides from the help text whether a path input gets a button to pick a file or a folder.
    param([object]$Parameter)

    if ($script:Tool.Command -eq 'Sync-AzureStorageDirectory' -and $Parameter.Name -eq 'Source') { return 'Folder' }
    if ($Parameter.Kind -notin 'Text', 'List' -or $Parameter.Name -notmatch '(Path|Folder)$' -or $Parameter.Name -in 'OUPath', 'TargetPath', 'CheckPath') { return }
    if ($Parameter.Name -eq 'MembershipBackupPath') { return 'NewCsv' }
    if ($Parameter.Name -eq 'TemplateVhdPath') { return 'File' }
    if ($script:Tool.Command -eq 'Backup-GroupPolicy' -and $Parameter.Name -eq 'DestinationPath') { return 'Folder' }
    if ($script:Tool.Command -eq 'Get-VirtualDiskHealth' -and $Parameter.Name -eq 'ScanPath') { return 'Folder' }
    if ($Parameter.Name -like '*Folder' -or $Parameter.Description -match '^Folder') { return 'Folder' }
    if ($Parameter.Description -match '\b(file|image|path of)\b' -and $Parameter.Description -notmatch '\bfolder\b') { 'File' }
}

function New-AppInput {
    # Builds the controls for one input. The entry keeps the parameter, its control and its error line together.
    param([Parameter(Mandatory)][object]$Parameter)

    $entry = [pscustomobject]@{ Parameter = $Parameter; Control = $null; Password = $null; Panel = [Windows.Controls.StackPanel]@{ Margin = '0,0,0,14' }; ErrorText = $null }
    $label = $Parameter.Label + $(if ($Parameter.Mandatory) { ' (required)' })
    if ($Parameter.Kind -ne 'Switch') { $null = $entry.Panel.Children.Add((New-AppText $label -Bold)) }

    $refresh = { $this.Tag.ErrorText.Visibility = 'Collapsed'; Update-AppForm }
    switch ($Parameter.Kind) {
        'Switch' {
            $entry.Control = [Windows.Controls.CheckBox]@{ Content = $label; Tag = $entry }
            $entry.Control.Add_Click($refresh)
        }
        'Choice' {
            $entry.Control = [Windows.Controls.ComboBox]@{ ItemsSource = @($Parameter.Choices); SelectedItem = $Parameter.Default; MinWidth = 240; HorizontalAlignment = 'Left'; Tag = $entry }
            $entry.Control.Add_SelectionChanged($refresh)
        }
        'Secret' {
            $entry.Control = [Windows.Controls.PasswordBox]@{ Tag = $entry }
            $entry.Control.Add_PasswordChanged($refresh)
        }
        'Credential' {
            $entry.Control = [Windows.Controls.TextBox]@{ Tag = $entry }
            $entry.Control.Add_TextChanged($refresh)
            $entry.Password = [Windows.Controls.PasswordBox]@{ Tag = $entry }
            $entry.Password.Add_PasswordChanged($refresh)
        }
        default {
            if ($Parameter.Kind -eq 'List' -and $Parameter.Choices) {
                $entry.Control = [Windows.Controls.WrapPanel]@{ Tag = $entry }
                foreach ($choice in $Parameter.Choices) {
                    $box = [Windows.Controls.CheckBox]@{ Content = $choice; IsChecked = $choice -in $Parameter.Default; Margin = '0,0,16,0'; Tag = $entry }
                    $box.Add_Click($refresh)
                    $null = $entry.Control.Children.Add($box)
                }
            }
            else {
                $text = if ($Parameter.Kind -eq 'List') { $Parameter.Default -join ', ' }
                elseif ($null -ne $Parameter.Default) { [Convert]::ToString($Parameter.Default, [cultureinfo]::InvariantCulture) }
                $entry.Control = [Windows.Controls.TextBox]@{ Text = $text; Tag = $entry }
                $entry.Control.Add_TextChanged($refresh)
            }
        }
    }
    [Windows.Automation.AutomationProperties]::SetName($entry.Control, $label)

    if ($Parameter.Kind -eq 'Credential') {
        [Windows.Automation.AutomationProperties]::SetName($entry.Control, "$label user name")
        [Windows.Automation.AutomationProperties]::SetName($entry.Password, "$label password")
        $pair = [Windows.Controls.Primitives.UniformGrid]@{ Columns = 2; Margin = '0,4,0,0' }
        foreach ($part in @{ Name = 'User name'; Control = $entry.Control }, @{ Name = 'Password'; Control = $entry.Password }) {
            $column = [Windows.Controls.StackPanel]@{ Margin = '0,0,8,0' }
            $null = $column.Children.Add((New-AppText $part.Name -Size 12 -Opacity 0.75))
            $null = $column.Children.Add($part.Control)
            $null = $pair.Children.Add($column)
        }
        $null = $entry.Panel.Children.Add($pair)
    }
    elseif ($pathKind = Get-AppPathKind $Parameter) {
        $row = [Windows.Controls.DockPanel]@{ Margin = '0,4,0,0' }
        $browse = [Windows.Controls.Button]@{ Content = 'Browse...'; Padding = '12,5'; Margin = '8,0,0,0'; Tag = @{ Entry = $entry; Kind = $pathKind } }
        [Windows.Automation.AutomationProperties]::SetName($browse, "Browse for $($Parameter.Label)")
        [Windows.Controls.DockPanel]::SetDock($browse, 'Right')
        $browse.Add_Click({
                if ($this.Tag.Kind -eq 'NewCsv') {
                    $dialog = [Microsoft.Win32.SaveFileDialog]@{ Filter = 'CSV files (*.csv)|*.csv'; DefaultExt = '.csv'; OverwritePrompt = $false }
                    if ($dialog.ShowDialog($script:Window)) { $this.Tag.Entry.Control.Text = $dialog.FileName }
                    return
                }
                $isList = $this.Tag.Entry.Parameter.Kind -eq 'List'
                $dialog = if ($this.Tag.Kind -eq 'Folder' -and ('Microsoft.Win32.OpenFolderDialog' -as [type])) { [Microsoft.Win32.OpenFolderDialog]::new() } else { [Microsoft.Win32.OpenFileDialog]::new() }
                $dialog.Multiselect = $isList
                if (-not $dialog.ShowDialog($script:Window)) { return }
                $chosen = if ($dialog -is [Microsoft.Win32.OpenFileDialog]) { $dialog.FileNames } else { $dialog.FolderNames }
                $this.Tag.Entry.Control.Text = if ($isList) {
                    @($chosen | ForEach-Object { '"' + $_.Replace('"', '""') + '"' }) -join ', '
                }
                else { @($chosen)[0] }
            })
        $null = $row.Children.Add($browse)
        $null = $row.Children.Add($entry.Control)
        $null = $entry.Panel.Children.Add($row)
    }
    else {
        if ($Parameter.Kind -ne 'Switch') { $entry.Control.Margin = '0,4,0,0' }
        $null = $entry.Panel.Children.Add($entry.Control)
    }

    $hint = $Parameter.Description
    if ($Parameter.Kind -eq 'List' -and -not $Parameter.Choices) { $hint += ' Separate with commas, double-quote items containing commas, or use @file.txt.' }
    if ($IsWindows -and $Parameter.Name -in 'InterfaceAlias', 'InterfaceName') { $hint += " Adapters here: $((Get-NetAdapter -ErrorAction SilentlyContinue).Name -join ', ')." }
    $null = $entry.Panel.Children.Add((New-AppText $hint.Trim() -Size 12 -Margin '0,4,0,0' -Opacity 0.75))
    $entry.ErrorText = New-AppText -Size 12 -Margin '0,4,0,0' -BrushKey 'SystemFillColorCriticalBrush'
    $entry.ErrorText.Visibility = 'Collapsed'
    $null = $entry.Panel.Children.Add($entry.ErrorText)
    $entry
}

function Get-AppInputValue {
    # Keep explicit list and policy defaults in the command preview.
    param([Parameter(Mandatory)][object]$Entry)

    $parameter = $Entry.Parameter
    if ($parameter.Kind -eq 'Switch') { return $(if ($Entry.Control.IsChecked) { $true }) }
    if ($parameter.Kind -eq 'Secret') {
        if ($Entry.Control.SecurePassword.Length) { return $Entry.Control.SecurePassword.Copy() }
        if ($parameter.Mandatory) { throw 'This one is required.' }
        return
    }
    if ($parameter.Kind -eq 'Credential') {
        $userName = $Entry.Control.Text.Trim()
        $password = $Entry.Password.SecurePassword
        if ($userName) {
            if (-not $password.Length) { throw 'Enter the password too.' }
            return [pscredential]::new($userName, $password.Copy())
        }
        if ($parameter.Mandatory -or $password.Length) { throw 'Enter the user name.' }
        return
    }

    $text = if ($parameter.Kind -eq 'Choice') { "$($Entry.Control.SelectedItem)" }
    elseif ($parameter.Kind -eq 'List' -and $parameter.Choices) { @($Entry.Control.Children | Where-Object IsChecked).Content -join ',' }
    else { $Entry.Control.Text.Trim() }
    if (-not $text) {
        if ($parameter.Mandatory) { throw 'This one is required.' }
        if ($parameter.ShowDefault -and $null -ne $parameter.Default) {
            if ($parameter.Kind -eq 'List') { throw 'Choose at least one item. Clearing all items cannot disable the default.' }
            throw "Enter a value or restore the default of $($parameter.Default)."
        }
        return
    }
    if (-not $parameter.ShowDefault -and -not $parameter.Mandatory -and $null -ne $parameter.Default -and $text -ceq [Convert]::ToString($parameter.Default, [cultureinfo]::InvariantCulture)) { return }
    ConvertTo-ToolboxValue -Parameter $parameter -Text $text
}

function Read-AppForm {
    # Returns the values the user entered. With -ShowError, marks each wrong input and returns nothing if there is one.
    param([switch]$ShowError)

    $argument = [ordered]@{}
    $firstWrong = $null
    foreach ($entry in $script:Inputs) {
        if ($entry.Panel.Visibility -ne 'Visible') { continue }
        try {
            $value = Get-AppInputValue $entry
            if ($ShowError -and $entry.Parameter.Name -eq 'MembershipBackupPath' -and $value -and (Test-Path -LiteralPath $value)) {
                throw 'Choose a new file. Membership backups cannot overwrite existing files.'
            }
            if ($null -ne $value) { $argument[$entry.Parameter.Name] = $value }
        }
        catch {
            if (-not $ShowError) { continue }
            $entry.ErrorText.Text = $_.Exception.Message
            $entry.ErrorText.Visibility = 'Visible'
            $firstWrong ??= $entry
        }
    }
    if ($firstWrong) {
        $firstWrong.Panel.BringIntoView()
        $null = $firstWrong.Control.Focus()
        return
    }
    $argument
}

function Update-AppForm {
    if ($script:Tool.Command -eq 'Set-TimeSource') {
        $fields = @{}
        foreach ($entry in $script:Inputs) { $fields[$entry.Parameter.Name] = $entry }
        $location = $fields.Location.Control.SelectedItem
        $regional = $location -and $location -ne 'Custom'
        Set-AppVisible $fields.TimeServer.Panel ($location -eq 'Custom')
        Set-AppVisible $fields.Provider.Panel $regional
        if ($regional) {
            $choices = @($script:TimeSources[$location].Keys)
            if (($fields.Provider.Parameter.Choices -join '|') -ne ($choices -join '|')) {
                $fields.Provider.Parameter.Choices = $choices
                $fields.Provider.Control.ItemsSource = $choices
            }
        }
    }
    # Only remoting credentials depend on ComputerName. Directory credentials also apply locally.
    $targets = @($script:Inputs | Where-Object { $_.Parameter.Name -eq 'ComputerName' })
    if ($targets) {
        $isRemote = @($targets | ForEach-Object { $_.Control.Text -split ',' } | Where-Object { -not (Test-LocalComputerName $_.Trim()) }).Count -gt 0
        foreach ($entry in $script:Inputs | Where-Object { $_.Parameter.RemoteOnly -and -not $_.Parameter.Mandatory }) { Set-AppVisible $entry.Panel $isRemote }
    }
    $script:ui.CommandText.Text = Get-ToolboxCommandText -Command $script:Tool.Command -Argument (Read-AppForm)
}

function Show-AppTool {
    # Opens the page of a tool with an empty form.
    param([Parameter(Mandatory)][object]$Tool)

    $script:Tool = $Tool
    Set-AppVisible $script:ui.EmptyText $false
    Set-AppVisible $script:ui.ToolPanel $true
    $script:ui.ToolTitle.Text = $Tool.Title
    $script:ui.ToolDescription.Text = $Tool.Description
    $script:ui.ToolUnavailable.Text = "You can't run this here: it $($Tool.Unavailable). $($Tool.Fix)".Trim()
    Set-AppVisible $script:ui.ToolUnavailable ($Tool.State -eq 'Unavailable')
    $script:ui.RunButton.IsEnabled = $Tool.State -eq 'Ready'
    $script:ui.RunButton.Content = if ($Tool.Command -eq 'Remove-ExpiredCertificate') { 'Scan for expired certificates' }
    elseif ($Tool.NeedsElevation) { 'Run as administrator' } else { 'Run' }
    $script:ui.StatusText.Text = ''

    $script:ui.Form.Children.Clear()
    $script:Inputs = @(Get-ToolboxParameter $Tool.Command | ForEach-Object { New-AppInput $_ })
    foreach ($entry in $script:Inputs) { $null = $script:ui.Form.Children.Add($entry.Panel) }
    if (-not $script:Inputs) { $null = $script:ui.Form.Children.Add((New-AppText 'This tool needs no input.' -Opacity 0.75)) }
    Clear-AppResult
    Hide-AppCertificateReview
    Hide-AppConfirmation
    Update-AppForm
}

#endregion

#region 4. Running tools

$script:Run = $null
$script:Result = @()
$script:MaximumRow = 5000

function Set-AppBusy {
    # One tool runs at a time, so the lists and the form are locked while it does.
    param([bool]$Busy)

    foreach ($name in 'CategoryList', 'ToolList', 'SearchBox', 'Form', 'AdminButton') { $script:ui[$name].IsEnabled = -not $Busy }
    Set-AppVisible $script:ui.StopButton, $script:ui.Progress $Busy
    Set-AppVisible $script:ui.RunButton (-not $Busy)
    $script:ui.StopButton.IsEnabled = $Busy
    $script:ui.StopButton.Content = 'Stop'
}

function Show-AppCertificateReview {
    param([Parameter(Mandatory)][object]$Plan)

    $script:CertificatePlan = $Plan
    $script:ui.CertificateSummary.Text = @($Plan.Summary, $script:Tool.Warning) -join [Environment]::NewLine
    $script:ui.CertificateChoices.Children.Clear()
    $script:ui.ReviewButton.IsEnabled = $false
    $eligibleCount = @($Plan.Candidates | Where-Object CanDelete).Count
    $script:ui.SelectAllCertificatesButton.IsEnabled = $eligibleCount -gt 0
    $script:ui.SelectAllCertificatesButton.Content = "Select all eligible ($eligibleCount)"
    $script:ui.CertificateHeading.Text = if (-not $Plan.Candidates) { 'No expired certificates found.' }
    elseif (-not $eligibleCount) { 'All expired certificates are protected.' }
    else { 'Select the expired certificates to delete. You will review your choices before anything changes.' }
    foreach ($item in $Plan.Candidates) {
        $box = [Windows.Controls.CheckBox]@{
            Content = New-AppText $item.Display
            Tag = $item.Number
            IsEnabled = $item.CanDelete
            IsChecked = $false
            Margin = '0,4,0,12'
        }
        [Windows.Automation.AutomationProperties]::SetName($box, $item.Display)
        $box.Add_Checked({ $script:ui.ReviewButton.IsEnabled = $true })
        $box.Add_Unchecked({ $script:ui.ReviewButton.IsEnabled = $true -in $script:ui.CertificateChoices.Children.IsChecked })
        $null = $script:ui.CertificateChoices.Children.Add($box)
    }
    Set-AppVisible $script:ui.FormScroll, $script:ui.ActionPanel $false
    Set-AppVisible $script:ui.CertificateReview, $script:ui.CertificateActions $true
    $script:ui.CertificateReview.ScrollToTop()
    $null = $script:ui.CertificateReview.Focus()
}

function Hide-AppCertificateReview {
    $script:CertificatePlan = $null
    $script:ui.ReviewButton.IsEnabled = $false
    $script:ui.CertificateChoices.Children.Clear()
    $script:ui.CertificateSummary.Text = ''
    Set-AppVisible $script:ui.CertificateReview, $script:ui.CertificateActions $false
    Set-AppVisible $script:ui.FormScroll, $script:ui.ActionPanel $true
}

function Show-AppConfirmation {
    param([Parameter(Mandatory)][Collections.IDictionary]$Argument, [string]$Summary)

    $script:ui.CommandText.Text = Get-ToolboxCommandText -Command $script:Tool.Command -Argument $Argument
    $isDisruptive = $script:Tool.Risk -eq 'Disruptive'
    $script:PendingArgument = $Argument
    $script:ui.ConfirmText.Text = (@($script:Tool.Warning, $Summary) | Where-Object { $_ }) -join [Environment]::NewLine
    $script:ui.ConfirmScroll.ScrollToTop()
    $script:ui.ConfirmButton.Content = if ($Argument.ConvertToUtf8) { 'Yes, convert and edit' } else { 'Go ahead' }
    $script:ui.CancelButton.Content = if ($Argument.ConvertToUtf8) { 'No, cancel' } else { 'Cancel' }
    $script:ui.ConfirmPanel.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, $(if ($isDisruptive) { 'SystemFillColorCriticalBackgroundBrush' } else { 'SystemFillColorCautionBackgroundBrush' }))
    $script:ui.ConfirmWord.Text = ''
    $script:ui.ConfirmButton.IsEnabled = -not $isDisruptive
    Set-AppVisible $script:ui.ConfirmWordPanel $isDisruptive
    Set-AppVisible $script:ui.ConfirmPanel $true
    Set-AppVisible $script:ui.ActionPanel $false
    # The values must stay as they were when the question was asked.
    $script:ui.Form.IsEnabled = $false
    $null = $(if ($isDisruptive) { $script:ui.ConfirmWord } else { $script:ui.CancelButton }).Focus()
}

function Hide-AppConfirmation {
    $script:PendingArgument = $null
    Set-AppVisible $script:ui.ConfirmPanel $false
    Set-AppVisible $script:ui.ActionPanel $true
    $script:ui.Form.IsEnabled = $true
}

function Add-AppMessage {
    param([string]$Text, [ValidateSet('Info', 'Warning', 'Error')][string]$Kind = 'Info')

    $brush = switch ($Kind) { 'Warning' { 'SystemFillColorCautionBrush' } 'Error' { 'SystemFillColorCriticalBrush' } }
    $prefix = if ($Kind -ne 'Info') { "${Kind}: " }
    $null = $script:ui.Messages.Children.Add((New-AppText "$prefix$($Text -replace '\e\[[\d;]*m')" -BrushKey $brush -Margin '0,0,0,4'))
    Show-AppResultArea
}

function Show-AppResultArea {
    if ($script:ui.ResultPanel.Visibility -eq 'Visible') { return }
    Set-AppVisible $script:ui.ResultPanel, $script:ui.ResultSplitter $true
    $script:ui.FormRow.Height = [Windows.GridLength]::new($(if ($script:Inputs) { 2 } else { 0.3 }), 'Star')
    $script:ui.ResultRow.Height = [Windows.GridLength]::new(3, 'Star')
}

function Clear-AppResult {
    $script:Result = @()
    $script:ui.Messages.Children.Clear()
    $script:ui.Detail.Children.Clear()
    $script:ui.ResultGrid.ItemsSource = $null
    $script:ui.ResultText.Text = ''
    Set-AppVisible $script:ui.ResultPanel, $script:ui.ResultSplitter, $script:ui.SaveButton, $script:ui.ResultGrid, $script:ui.ResultText, $script:ui.DetailSplitter $false
    $script:ui.FormRow.Height = [Windows.GridLength]::new(1, 'Star')
    $script:ui.ResultRow.Height = [Windows.GridLength]::new(0)
}

function Start-AppTool {
    # Runs a tool in the background session. The timer collects what it returns.
    param([Parameter(Mandatory)][Collections.IDictionary]$Argument, [switch]$Prepare)

    Clear-AppResult
    if ($script:Loading) {
        try { $null = $script:Loading.Shell.EndInvoke($script:Loading.Handle) }
        catch { Add-AppMessage "The tools could not be loaded. $($_.Exception.GetBaseException().Message)" -Kind Error; return }
        $script:Loading.Shell.Dispose()
        $script:Loading = $null
    }
    $shell = [powershell]::Create()
    $shell.Runspace = $script:Runspace
    if ($Prepare) {
        # Inspect the targets and service identities in the worker that will perform the change.
        $null = $shell.AddCommand('Get-ToolboxRunPlan').AddParameter('Command', $script:Tool.Command).AddParameter('Argument', $Argument).AddParameter('ErrorAction', 'Stop')
    }
    else {
        $null = $shell.AddCommand($script:Tool.Command)
        foreach ($name in $Argument.Keys) { $null = $shell.AddParameter($name, $Argument[$name]) }
    }
    $output = [Management.Automation.PSDataCollection[psobject]]::new()
    $source = [Management.Automation.PSDataCollection[psobject]]::new()
    $source.Complete()
    $runId = [guid]::NewGuid()
    if (-not $Prepare) {
        Write-ToolboxAudit $runId $script:Tool 'Windows app' 'Started' -WarningVariable auditWarnings
        if ($auditWarnings) { Add-AppMessage "$auditWarnings" -Kind Warning }
    }
    $script:Run = @{
        Id = $runId
        Preparing = [bool]$Prepare
        Shell = $shell; Output = $output; Started = [datetime]::UtcNow; Seen = @{ Error = 0; Warning = 0; Information = 0; Output = 0 }; IsStopping = $false
        Handle    = $shell.BeginInvoke($source, $output)
    }
    Set-AppBusy $true
    $script:ui.StatusText.Text = if ($Prepare) { 'Checking targets...' } else { 'Running...' }
    $script:Timer.Start()
}

function Read-AppStream {
    # Adds new errors, warnings and messages of the running tool to the window.
    if ($script:Tool.Command -eq 'Watch-AzureFunctionAppLog' -and $script:Run.Seen.Output -lt $script:Run.Output.Count) {
        Show-AppResultArea
        Set-AppVisible $script:ui.ResultText $true
        $script:ui.TableRow.Height = [Windows.GridLength]::new(1, 'Star')
        $script:ui.DetailRow.Height = [Windows.GridLength]::new(0)
        $count = $script:Run.Output.Count
        while ($script:Run.Seen.Output -lt $count) {
            $line = $script:Run.Output[$script:Run.Seen.Output++]
            $script:ui.ResultText.AppendText((ConvertTo-AppText $line) + [Environment]::NewLine)
        }
        $script:ui.ResultText.ScrollToEnd()
    }
    $streams = $script:Run.Shell.Streams
    foreach ($name in 'Error', 'Warning', 'Information') {
        while ($script:Run.Seen[$name] -lt $streams.$name.Count) {
            $record = $streams.$name[$script:Run.Seen[$name]++]
            switch ($name) {
                'Error' { Add-AppMessage $record.Exception.Message -Kind Error }
                'Warning' { Add-AppMessage $record.Message -Kind Warning }
                'Information' {
                    if ('ToolboxElevation' -in $record.Tags) {
                        $script:Run.Elevating = $true
                        $script:ui.StopButton.Content = 'Stop waiting'
                        Add-AppMessage 'An approved administrator command can keep running if you close the app or select Stop waiting.' -Kind Warning
                    }
                    else { Add-AppMessage "$($record.MessageData)" }
                }
            }
        }
    }
}

function Update-AppRun {
    # Called by the timer while a tool runs, and once more when it has ended.
    Read-AppStream
    $elapsed = ([datetime]::UtcNow - $script:Run.Started)
    $time = if ($elapsed.TotalMinutes -ge 1) { '{0:0} min {1:0} s' -f [math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds } else { '{0:0.0} s' -f $elapsed.TotalSeconds }
    if (-not $script:Run.Handle.IsCompleted) {
        $progress = $script:Run.Shell.Streams.Progress
        $step = if ($progress.Count -and $progress[$progress.Count - 1].RecordType -ne 'Completed') { "$($progress[$progress.Count - 1].Activity): $($progress[$progress.Count - 1].StatusDescription)  " }
        $script:ui.StatusText.Text = if ($script:Run.IsStopping) { 'Stopping...' } else { "${step}Running, $time, $($script:Run.Output.Count) results so far" }
        return
    }

    $script:Timer.Stop()
    $state = $script:Run.Shell.InvocationStateInfo
    $runId = $script:Run.Id
    $preparing = $script:Run.Preparing
    $elevating = $script:Run.Elevating
    $hadErrors = $script:Run.Shell.HadErrors -or $script:Run.Shell.Streams.Error.Count
    $output = @($script:Run.Output)
    if (-not $preparing) { $script:Result = $output }
    $script:Run.Shell.Dispose()
    $script:Run = $null
    Set-AppBusy $false
    if ($state.State -eq 'Failed') { Add-AppMessage $state.Reason.Message -Kind Error }
    if ($preparing) {
        if ($state.State -eq 'Completed' -and -not $hadErrors -and $output.Count -eq 1 -and $null -ne $output[0].Argument) {
            $script:ui.StatusText.Text = ''
            if ($script:Tool.Command -eq 'Remove-ExpiredCertificate') { Show-AppCertificateReview $output[0] }
            else { Show-AppConfirmation -Argument $output[0].Argument -Summary $output[0].Summary }
        }
        else { $script:ui.StatusText.Text = 'Preparation stopped or failed. The command was not run.' }
        return
    }
    $outcome = switch ("$($state.State)") {
        'Failed' { 'Failed' }
        'Stopped' { 'Stopped' }
        default { if ($hadErrors) { 'Finished with errors' } else { 'Finished' } }
    }
    Write-ToolboxAudit $runId $script:Tool 'Windows app' $outcome $output.Count -WarningVariable auditWarnings
    if ($auditWarnings) { Add-AppMessage "$auditWarnings" -Kind Warning }
    $script:ui.StatusText.Text = "$outcome after $time. " + $(if (-not $script:Result) { 'There is nothing to show.' }
        elseif ($script:Result[0] -isnot [string]) { "Results: $($script:Result.Count)" + $(if ($script:Result.Count -gt $script:MaximumRow) { ", showing the first $($script:MaximumRow). A saved file has them all." }) })
    if ($script:Result) { Show-AppResult }
    if ($outcome -eq 'Stopped' -and $elevating) {
        $script:ui.StatusText.Text = 'Stopped waiting. The administrator command may still be running.'
    }
    if ($script:Tool.Risk -ne 'Read') { Import-AppTool }
}

function ConvertTo-AppText {
    param([object]$Value)

    if ($null -eq $Value) { return '' }
    if ($Value -is [string]) { return $Value -replace '\e\[[\d;]*m' }
    if ($Value -is [Collections.IDictionary]) { return @($Value.Keys | ForEach-Object { "$_ = $(ConvertTo-AppText $Value[$_])" }) -join '; ' }
    if ($Value -is [Management.Automation.PSCustomObject]) { return @($Value.PSObject.Properties | ForEach-Object { "$($_.Name) = $(ConvertTo-AppText $_.Value)" }) -join '; ' }
    if ($Value -is [Collections.IEnumerable]) { return @($Value | ForEach-Object { ConvertTo-AppText $_ }) -join ', ' }
    if ($Value -is [datetime]) { return $Value.ToString('g', [cultureinfo]::CurrentCulture) }
    if ($Value -is [IFormattable]) { return $Value.ToString($null, [cultureinfo]::CurrentCulture) }
    "$Value"
}

function Set-AppGridSource {
    # Fills a grid with objects. Numbers and dates keep their type, so that they sort correctly.
    param([Parameter(Mandatory)][Windows.Controls.DataGrid]$Grid, [Parameter(Mandatory)][object[]]$InputObject, [string[]]$Column)

    if (-not $Column) {
        $seen = [Collections.Generic.HashSet[string]]::new()
        $Column = @(foreach ($item in $InputObject) { foreach ($property in $item.PSObject.Properties) { if ($seen.Add($property.Name)) { $property.Name } } })
    }
    $table = [Data.DataTable]::new()
    $null = $table.Columns.Add('Row', [int])
    $Grid.ItemsSource = $null
    $Grid.Columns.Clear()
    $sortable = [int], [long], [uint], [ulong], [double], [decimal], [datetime]
    $columnTypes = for ($i = 0; $i -lt $Column.Count; $i++) {
        $name = $Column[$i]
        $types = @($InputObject.ForEach({ $value = $_.$name; if ($null -ne $value) { $value.GetType() } }) | Select-Object -Unique)
        $type = if ($types.Count -eq 1 -and $types[0] -in $sortable) { $types[0] } else { [string] }
        $null = $table.Columns.Add("c$i", $type)
        # The binding uses c0, c1 and so on, because a property name can contain characters that a binding path cannot.
        $binding = [Windows.Data.Binding]::new("c$i")
        $binding.ConverterCulture = [cultureinfo]::CurrentCulture
        if ($type -eq [datetime]) { $binding.StringFormat = 'g' }
        $Grid.Columns.Add([Windows.Controls.DataGridTextColumn]@{ Header = $name; Binding = $binding; SortMemberPath = "c$i" })
        $type
    }
    $columnTypes = @($columnTypes)
    for ($r = 0; $r -lt $InputObject.Count; $r++) {
        $row = $table.NewRow()
        $row[0] = $r
        for ($i = 0; $i -lt $Column.Count; $i++) {
            $value = $InputObject[$r].($Column[$i])
            $row[$i + 1] = if ($columnTypes[$i] -eq [string]) { ConvertTo-AppText $value } elseif ($null -eq $value) { [DBNull]::Value } else { $value.PSObject.BaseObject }
        }
        $table.Rows.Add($row)
    }
    $Grid.ItemsSource = $table.DefaultView
}

function Show-AppDetail {
    # Shows every property of one result, with a table for each property that holds a list of objects.
    param([Parameter(Mandatory)][object]$InputObject)

    $script:ui.Detail.Children.Clear()
    $nested = @(Get-NestedProperty $InputObject)
    $sheet = [Windows.Controls.Grid]::new()
    $sheet.ColumnDefinitions.Add([Windows.Controls.ColumnDefinition]@{ Width = 'Auto' })
    $sheet.ColumnDefinitions.Add([Windows.Controls.ColumnDefinition]::new())
    $line = 0
    foreach ($property in $InputObject.PSObject.Properties | Where-Object Name -NotIn $nested) {
        $sheet.RowDefinitions.Add([Windows.Controls.RowDefinition]@{ Height = 'Auto' })
        $name = New-AppText $property.Name -Opacity 0.75 -Margin '0,3,20,3'
        $display = if ($property.Name -eq 'NewPassword' -and $property.Value -is [securestring]) {
            [Net.NetworkCredential]::new('', $property.Value).Password
        }
        else { ConvertTo-AppText $property.Value }
        $value = [Windows.Controls.TextBox]@{ Text = $display; IsReadOnly = $true; TextWrapping = 'Wrap'; BorderThickness = 0; Background = 'Transparent'; Padding = 0; MinHeight = 0; VerticalAlignment = 'Center' }
        [Windows.Automation.AutomationProperties]::SetName($value, $property.Name)
        [Windows.Controls.Grid]::SetColumn($value, 1)
        foreach ($element in $name, $value) {
            [Windows.Controls.Grid]::SetRow($element, $line)
            $null = $sheet.Children.Add($element)
        }
        $line++
    }
    $null = $script:ui.Detail.Children.Add($sheet)
    foreach ($name in $nested) {
        $null = $script:ui.Detail.Children.Add((New-AppText $name -Bold -Margin '0,14,0,6'))
        $grid = [Windows.Controls.DataGrid]@{ AutoGenerateColumns = $false; IsReadOnly = $true; CanUserAddRows = $false; HeadersVisibility = 'Column'; GridLinesVisibility = 'Horizontal'; MaxHeight = 320; MaxColumnWidth = 420 }
        Set-AppGridSource -Grid $grid -InputObject @($InputObject.$name | Select-Object -First $script:MaximumRow)
        $null = $script:ui.Detail.Children.Add($grid)
    }
}

function Show-AppResult {
    Show-AppResultArea
    Set-AppVisible $script:ui.SaveButton $true
    if ($script:Result[0] -is [string]) {
        $script:ui.ResultText.Text = ($script:Result | ForEach-Object { ConvertTo-AppText $_ }) -join "`r`n"
        Set-AppVisible $script:ui.ResultText $true
        $script:ui.TableRow.Height = [Windows.GridLength]::new(1, 'Star')
        $script:ui.DetailRow.Height = [Windows.GridLength]::new(0)
        return
    }

    # A single result reads better as a list of its properties than as a table with one row.
    if ($script:Result.Count -eq 1) {
        $script:ui.TableRow.Height = [Windows.GridLength]::new(0)
        $script:ui.DetailRow.Height = [Windows.GridLength]::new(1, 'Star')
        Show-AppDetail $script:Result[0]
        return
    }
    $shown = @($script:Result | Select-Object -First $script:MaximumRow)
    $nested = @(Get-NestedProperty $shown[0])
    $columns = if ($script:Tool.Columns) { $script:Tool.Columns } elseif ($nested) { @($shown[0].PSObject.Properties.Name | Where-Object { $_ -notin $nested }) }
    Set-AppGridSource -Grid $script:ui.ResultGrid -InputObject $shown -Column $columns
    $script:ui.TableRow.Height = [Windows.GridLength]::new(1, 'Star')
    $script:ui.DetailRow.Height = [Windows.GridLength]::new(0)
    Set-AppVisible $script:ui.ResultGrid $true
}

function Save-AppResult {
    $isText = $script:Result[0] -is [string]
    $extension = if ($isText) { 'txt' } elseif (Get-NestedProperty $script:Result[0]) { 'json' } else { 'csv' }
    $filters = [ordered]@{ csv = 'CSV file|*.csv'; json = 'JSON file|*.json'; txt = 'Text file|*.txt' }
    if ($isText) { $filters.Remove('csv') }
    $dialog = [Microsoft.Win32.SaveFileDialog]@{
        FileName         = '{0}_{1:yyyyMMdd-HHmmss}.{2}' -f ($script:Tool.Command -replace '^\w+-'), (Get-Date), $extension
        InitialDirectory = [Environment]::GetFolderPath('MyDocuments')
        Filter           = $filters.Values -join '|'
        FilterIndex      = [array]::IndexOf(@($filters.Keys), $extension) + 1
        DefaultExt       = $extension
    }
    if (-not $dialog.ShowDialog($script:Window)) { return }
    try {
        Export-ToolboxResult -InputObject $script:Result -Path $dialog.FileName
        $script:ui.StatusText.Text = "Saved to $($dialog.FileName)"
    }
    catch { Add-AppMessage "The result was not saved. $($_.Exception.Message)" -Kind Error }
}

function Restart-AppAsAdministrator {
    $argumentList = '-NoProfile', '-ExecutionPolicy', (Get-ExecutionPolicy), '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`""
    if ($script:ToolboxAuditFile) {
        $directory = (Split-Path -Parent $script:ToolboxAuditFile).TrimEnd('\') + '\.'
        $argumentList += '-AuditDirectory', "`"$directory`""
    }
    try {
        Start-Process -FilePath 'pwsh.exe' -WorkingDirectory $script:WorkingDirectory -Verb RunAs -ArgumentList $argumentList -ErrorAction Stop
        $script:Window.Close()
    }
    catch { $script:ui.FooterText.Text = "Not restarted: $($_.Exception.GetBaseException().Message)" }
}

#endregion

$ui.SearchBox.Add_TextChanged({
        Set-AppVisible $script:ui.SearchHint (-not $script:ui.SearchBox.Text)
        if (-not $script:IsUpdatingList) { Update-AppToolList }
    })
$ui.CategoryList.Add_SelectionChanged({
        $chosen = $script:ui.CategoryList.SelectedItem
        if ($script:IsUpdatingList -or -not $chosen) { return }
        $script:Category = $chosen.Name
        $script:IsUpdatingList = $true
        $script:ui.SearchBox.Text = ''
        $script:IsUpdatingList = $false
        Update-AppToolList
    })
$ui.ToolList.Add_SelectionChanged({
        $chosen = $script:ui.ToolList.SelectedItem
        if (-not $script:IsUpdatingList -and $chosen) { Show-AppTool $chosen }
    })
$ui.RunButton.Add_Click({
        $argument = Read-AppForm -ShowError
        if ($null -eq $argument) { return }
        $script:ui.CommandText.Text = Get-ToolboxCommandText -Command $script:Tool.Command -Argument $argument
        $azureChange = Test-AzureChangeCommand $script:Tool.Command
        if ($script:Tool.Risk -eq 'Read' -or ($azureChange -and -not $argument.Execute)) { Start-AppTool $argument }
        elseif ($azureChange -or $script:Tool.Command -in 'Edit-TextInFile', 'Remove-ExpiredCertificate' -or (Test-CloudWriteCommand $script:Tool.Command)) {
            Start-AppTool -Argument $argument -Prepare
        }
        else {
            try { $plan = Get-ToolboxRunPlan -Command $script:Tool.Command -Argument $argument -ErrorAction Stop }
            catch { Add-AppMessage "Unable to prepare the command. $($_.Exception.Message)" -Kind Error; return }
            Show-AppConfirmation -Argument $plan.Argument -Summary $plan.Summary
        }
    })
$ui.BackButton.Add_Click({ Hide-AppCertificateReview })
$ui.SelectAllCertificatesButton.Add_Click({
        foreach ($box in $script:ui.CertificateChoices.Children) {
            if ($box.IsEnabled) { $box.IsChecked = $true }
        }
    })
$ui.ReviewButton.Add_Click({
        $numbers = @($script:ui.CertificateChoices.Children | Where-Object { $_.IsEnabled -and $_.IsChecked } | ForEach-Object Tag)
        if (-not $numbers) { return }
        try { $plan = Complete-CertificateRemovalPlan -Plan $script:CertificatePlan -Number $numbers -ErrorAction Stop }
        catch { Add-AppMessage "Unable to prepare the command. $($_.Exception.Message)" -Kind Error; return }
        Hide-AppCertificateReview
        Show-AppConfirmation -Argument $plan.Argument -Summary $plan.Summary
    })
$ui.ConfirmWord.Add_TextChanged({ $script:ui.ConfirmButton.IsEnabled = $script:ui.ConfirmWord.Text -ceq 'RUN' })
$ui.ConfirmButton.Add_Click({
        $argument = $script:PendingArgument
        Hide-AppConfirmation
        Start-AppTool $argument
    })
$ui.CancelButton.Add_Click({
        Hide-AppConfirmation
        if ($script:Tool.Command -eq 'Remove-ExpiredCertificate' -or (Test-AzureChangeCommand $script:Tool.Command)) { Update-AppForm }
        $script:ui.StatusText.Text = 'Cancelled. Nothing was changed.'
    })
$ui.StopButton.Add_Click({
        $script:Run.IsStopping = $true
        $script:ui.StopButton.IsEnabled = $false
        $null = $script:Run.Shell.BeginStop($null, $null)
    })
$ui.CopyButton.Add_Click({
        try {
            [Windows.Clipboard]::SetText($script:ui.CommandText.Text)
            $script:ui.StatusText.Text = 'Command copied.'
        }
        catch { $script:ui.StatusText.Text = 'Another program is using the clipboard. Try again.' }
    })
$ui.SaveButton.Add_Click({ Save-AppResult })
$ui.AdminButton.Add_Click({ Restart-AppAsAdministrator })
$ui.ResultGrid.Add_SelectionChanged({
        $row = $script:ui.ResultGrid.SelectedItem
        if ($row -isnot [Data.DataRowView]) { return }
        if ($script:ui.DetailRow.Height.Value -eq 0) { $script:ui.DetailRow.Height = [Windows.GridLength]::new(1, 'Star') }
        Set-AppVisible $script:ui.DetailSplitter $true
        Show-AppDetail $script:Result[$row['Row']]
        $script:ui.DetailScroll.ScrollToTop()
    })
$Window.Add_PreviewKeyDown({
        if ($_.Key -eq 'F' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control') {
            $null = $script:ui.SearchBox.Focus()
            $script:ui.SearchBox.SelectAll()
            $_.Handled = $true
        }
    })
$Window.Add_Closing({
        if (-not $script:Run) { return }
        $message = if ($script:Run.Elevating) { 'An approved administrator command may continue after the app closes. Close the app?' }
        else { "$($script:Tool.Title) is still running. Stop it and close the app?" }
        $answer = [Windows.MessageBox]::Show($script:Window, $message, 'Admin Toolbox', 'YesNo', 'Warning', 'No')
        if ($answer -ne 'Yes') { $_.Cancel = $true }
    })

# Without this, an error in one of the actions above would close the app.
$Window.Dispatcher.Add_UnhandledException({
        $_.Handled = $true
        Add-AppMessage "The app ran into a problem. $($_.Exception.GetBaseException().Message)" -Kind Error
    })

$script:Timer = [Windows.Threading.DispatcherTimer]@{ Interval = [timespan]::FromMilliseconds(200) }
$script:Timer.Add_Tick({ Update-AppRun })

# Tools run in a session of their own. It stays open, so a sign-in made by one tool still works for the next.
$script:Runspace = [runspacefactory]::CreateRunspace()
$script:Runspace.ApartmentState = 'STA'
$script:Runspace.ThreadOptions = 'ReuseThread'
$script:Runspace.Open()
$loader = [powershell]::Create()
$loader.Runspace = $script:Runspace
$script:WorkingDirectory = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.Path
$null = $loader.AddScript({
        param($Path, $Location)
        Set-Location -LiteralPath $Location -ErrorAction Stop
        . $Path
    }).AddArgument($script:ToolboxPath).AddArgument($script:WorkingDirectory)
$script:Loading = @{ Shell = $loader; Handle = $loader.BeginInvoke() }

try {
    Set-AppVisible $ui.AdminButton (-not (Test-ToolboxAdministrator))
    Import-AppTool
    $Window.Width = [math]::Min($Window.Width, [Windows.SystemParameters]::WorkArea.Width)
    $Window.Height = [math]::Min($Window.Height, [Windows.SystemParameters]::WorkArea.Height)
    $null = $Window.ShowDialog()
}
finally {
    $script:Timer.Stop()
    if ($script:Run) {
        $null = $script:Run.Shell.BeginStop($null, $null)
        if (-not $script:Run.Preparing) {
            Write-ToolboxAudit $script:Run.Id $script:Tool 'Windows app' 'Window closed' $script:Run.Output.Count
        }
    }
    # CloseAsync would leave the thread of the session behind, and PowerShell would never exit.
    $script:Runspace.Dispose()
}
