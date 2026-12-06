# GUI.psm1 - the main window (XAML\MainWindow.xaml) and its behaviour.
#
# The window only collects choices and shows progress. The work is done by:
#   Providers.psm1   provider discovery and instances
#   Settings.psm1    config.json with encrypted secrets
#   Generation.psm1  CSV parsing, output naming and the background generation job
#
# The helpers above Show-TTSMainWindow need no WPF, so they are unit-tested on any platform.

foreach ($dependency in @('Logging', 'Settings', 'Generation', 'Providers')) {
    # -Global so that the GUI and the caller share one copy (Providers keeps the loaded provider list)
    if (-not (Get-Module -Name $dependency)) { Import-Module (Join-Path $PSScriptRoot "$dependency.psm1") -Global }
}

$script:AudioExtensions = @('mp3', 'wav', 'ogg', 'opus', 'aac', 'flac', 'pcm', 'webm')
$script:Ui = $null

#region Pure helpers

function ConvertTo-TTSOptionKey {
    <#
    .SYNOPSIS
    Maps a GetVoiceOptions() list name to the setting key the provider reads (Voices -> Voice).
    #>
    param([Parameter(Mandatory = $true)][string]$ListName)
    if ($ListName.EndsWith('ies')) { return $ListName.Substring(0, $ListName.Length - 3) + 'y' }
    if ($ListName.EndsWith('s')) { return $ListName.Substring(0, $ListName.Length - 1) }
    return $ListName
}

function Get-TTSVoiceOptionLists {
    <#
    .SYNOPSIS
    Turns a provider's GetVoiceOptions() result into the drop-downs shown under Voice Selection.
    .OUTPUTS
    One hashtable per list: Key (setting name), Label, Items, Selected. Voices come first; Formats are
    excluded because they are shown as the output file type.
    #>
    param(
        [Parameter(Mandatory = $true)][hashtable]$VoiceOptions,
        [hashtable]$Current = @{}
    )
    $skip = @('Defaults', 'SupportsAdvanced', 'Formats')
    $defaults = if ($VoiceOptions.Defaults) { $VoiceOptions.Defaults } else { @{} }
    $names = @($VoiceOptions.Keys | Where-Object { $skip -notcontains $_ -and $VoiceOptions[$_] -is [System.Collections.IEnumerable] -and $VoiceOptions[$_] -isnot [string] } | Sort-Object)
    if ($names -contains 'Voices') { $names = @('Voices') + @($names | Where-Object { $_ -ne 'Voices' }) }
    $lists = @()
    foreach ($name in $names) {
        $key = ConvertTo-TTSOptionKey $name
        $items = @($VoiceOptions[$name] | ForEach-Object { [string]$_ })
        $selected = $null
        if ($Current -and $Current.ContainsKey($key) -and "$($Current[$key])" -ne '') { $selected = [string]$Current[$key] }
        elseif ($defaults.ContainsKey($name)) { $selected = [string]$defaults[$name] }
        elseif ($items.Count -gt 0) { $selected = $items[0] }
        $lists += @{ Key = $key; Label = $key; Items = $items; Selected = $selected }
    }
    return , $lists
}

function Get-TTSFormatChoice {
    <#
    .SYNOPSIS
    Works out which output formats to offer and which one to select.
    .OUTPUTS
    @{ Formats; Selected; PassToProvider } - PassToProvider is $false when the provider chooses its own
    encoding (its voice options have no Formats list), so the GUI must not override it.
    #>
    param(
        [Parameter(Mandatory = $true)][hashtable]$VoiceOptions,
        [string[]]$SupportedFormats = @('mp3'),
        [string]$Preferred
    )
    $fromOptions = $VoiceOptions.ContainsKey('Formats') -and @($VoiceOptions.Formats).Count -gt 0
    $formats = @(if ($fromOptions) { $VoiceOptions.Formats | ForEach-Object { [string]$_ } } else { $SupportedFormats })
    if ($formats.Count -eq 0) { $formats = @('mp3') }
    $selected = $formats[0]
    if ($Preferred -and $formats -contains $Preferred) { $selected = $Preferred }
    elseif ($VoiceOptions.Defaults -and $VoiceOptions.Defaults.Formats -and $formats -contains $VoiceOptions.Defaults.Formats) { $selected = [string]$VoiceOptions.Defaults.Formats }
    return @{ Formats = $formats; Selected = $selected; PassToProvider = $fromOptions }
}

function ConvertTo-TTSFileExtension {
    <#
    .SYNOPSIS
    File extension for a provider format name (mp3_44100_128 -> mp3).
    #>
    param([Parameter(Mandatory = $true)][string]$Format)
    $extension = $Format.Split('_')[0].ToLowerInvariant().TrimStart('.')
    if ($extension -eq 'pcm') { return 'wav' }
    return $extension
}

function New-TTSGenerationRequest {
    <#
    .SYNOPSIS
    Validates what the user entered and builds the job list.
    .PARAMETER Output
    Single mode: a folder (file named speech_<time>) or a full file path. Bulk mode: a folder.
    .OUTPUTS
    @{ Jobs; Errors; OutputDirectory }. Errors lists problems that stop generation; rows with
    problems are still returned as jobs carrying an Error so they are reported, not lost.
    #>
    param(
        [switch]$BulkMode,
        [string]$InputFile,
        [string]$Output,
        [string]$Text,
        [string]$Format = 'mp3'
    )
    $errors = @()
    $extension = ConvertTo-TTSFileExtension $Format
    $result = @{ Jobs = @(); Errors = $errors; OutputDirectory = $null }

    if ([string]::IsNullOrWhiteSpace($Output)) {
        $result.Errors = @('Choose where to save the audio (Output).')
        return $result
    }
    $Output = $Output.Trim().Trim('"')
    $outputExtension = [System.IO.Path]::GetExtension($Output).TrimStart('.').ToLowerInvariant()
    $outputIsFile = $script:AudioExtensions -contains $outputExtension

    if ($BulkMode) {
        if ($outputIsFile) { $result.Errors = @('In bulk mode Output must be a folder, not a file.'); return $result }
        if ([string]::IsNullOrWhiteSpace($InputFile)) { $result.Errors = @('Choose a CSV file for bulk mode.'); return $result }
        try { $rows = @(Import-TTSScript -Path $InputFile.Trim().Trim('"')) } catch {
            $result.Errors = @($_.Exception.Message)
            return $result
        }
        $result.OutputDirectory = $Output
        $result.Jobs = @(New-TTSJobList -Rows $rows -OutputDirectory $Output -Extension $extension)
        if (@($result.Jobs | Where-Object { -not $_.Error }).Count -eq 0) { $result.Errors = @('The CSV has no usable rows.') }
        return $result
    }

    if ([string]::IsNullOrWhiteSpace($Text)) { $result.Errors = @('Enter some text to convert.'); return $result }
    if ($outputIsFile) {
        $directory = [System.IO.Path]::GetDirectoryName($Output)
        $name = [System.IO.Path]::GetFileNameWithoutExtension($Output)
    } else {
        $directory = $Output
        $name = 'speech_' + (Get-Date -Format 'yyyyMMdd_HHmmss')
    }
    if ([string]::IsNullOrWhiteSpace($directory)) { $directory = (Get-Location).Path }
    $result.OutputDirectory = $directory
    $result.Jobs = @(New-TTSJobList -Rows @([PSCustomObject]@{ Row = 1; Text = $Text.Trim(); FileName = $name }) -OutputDirectory $directory -Extension $extension)
    return $result
}

function Format-TTSLogLine {
    param([string]$Level = 'INFO', [string]$Message, [datetime]$Time = (Get-Date))
    return '[{0}] {1,-7} {2}' -f $Time.ToString('HH:mm:ss'), $Level, $Message
}

#endregion

#region Window behaviour (WPF)

function Write-GuiLog {
    param([string]$Message, [string]$Level = 'INFO', [switch]$NoFile, [datetime]$Time = (Get-Date))
    $Message = Protect-LogText $Message
    if (-not $NoFile -and (Get-Command -Name Add-ApplicationLog -ErrorAction SilentlyContinue)) {
        Add-ApplicationLog -Module 'GUI' -Message $Message -Level $Level
    }
    if ($script:Ui -and $script:Ui.C.LogOutput) {
        $script:Ui.C.LogOutput.AppendText((Format-TTSLogLine -Level $Level -Message $Message -Time $Time) + [Environment]::NewLine)
        $script:Ui.C.LogOutput.ScrollToEnd()
    }
}

function Set-GuiStatus {
    param([string]$Text)
    $script:Ui.C.ProgressStatus.Text = $Text
}

function Set-GuiIndicator {
    param($Control, [string]$Text, [ValidateSet('Good', 'Warn', 'Bad')][string]$State)
    $colours = @{ Good = '#FF4EC9B0'; Warn = '#FFFFCC00'; Bad = '#FFFF6B6B' }
    $Control.Text = $Text
    $Control.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($colours[$State])
}

function Get-GuiComboValue {
    param($Combo)
    if ($Combo.IsEditable -and -not [string]::IsNullOrWhiteSpace($Combo.Text)) { return $Combo.Text.Trim() }
    $item = $Combo.SelectedItem
    if ($null -eq $item) { return $null }
    if ($item -is [System.Windows.Controls.ComboBoxItem]) {
        if ($null -ne $item.Tag) { return [string]$item.Tag }
        return [string]$item.Content
    }
    return [string]$item
}

function Set-GuiComboItems {
    param($Combo, [string[]]$Items, [string]$Selected)
    $Combo.Items.Clear()
    foreach ($value in $Items) { [void]$Combo.Items.Add($value) }
    if ($Selected) {
        if ($Items -contains $Selected) { $Combo.SelectedItem = $Selected } elseif ($Combo.IsEditable) { $Combo.Text = $Selected }
    } elseif ($Items.Count -gt 0) { $Combo.SelectedIndex = 0 }
}

function Get-GuiProviderState {
    # Hashtables for the selected provider inside the settings, created on first use
    $name = $script:Ui.ProviderName
    if (-not $script:Ui.Settings.Providers.ContainsKey($name)) { $script:Ui.Settings.Providers[$name] = @{} }
    if (-not $script:Ui.Settings.VoiceOptions.ContainsKey($name)) { $script:Ui.Settings.VoiceOptions[$name] = @{} }
    return @{ Config = $script:Ui.Settings.Providers[$name]; Voice = $script:Ui.Settings.VoiceOptions[$name] }
}

function Update-GuiProviderStatus {
    $provider = $script:Ui.Provider
    if (-not $provider) {
        Set-GuiIndicator $script:Ui.C.ConfigurationStatus 'No provider' 'Bad'
        return
    }
    $validation = $provider.ValidateConfiguration($provider.Configuration)
    if ($validation.IsValid) {
        Set-GuiIndicator $script:Ui.C.ConfigurationStatus 'Configured' 'Good'
    } else {
        Set-GuiIndicator $script:Ui.C.ConfigurationStatus 'Not Configured' 'Warn'
        $script:Ui.C.ConfigurationStatus.ToolTip = ($validation.Errors -join [Environment]::NewLine)
    }
    $script:Ui.C.Connect.IsEnabled = $validation.IsValid
}

function Save-GuiVoiceSelections {
    # Copies the drop-down choices into the settings and the provider instance
    if (-not $script:Ui.Provider) { return }
    $state = Get-GuiProviderState
    foreach ($entry in $script:Ui.OptionCombos) {
        $value = Get-GuiComboValue $entry.Combo
        if ($value) { $state.Voice[$entry.Key] = $value }
    }
    $format = Get-GuiComboValue $script:Ui.C.FileTypeSelect
    if ($format) { $script:Ui.Settings.Output.Format = $format }
    $script:Ui.Provider.VoiceOptions = $state.Voice.Clone()
}

function Update-GuiVoiceOptions {
    $panel = $script:Ui.C.VoiceOptionsPanel
    $panel.Children.Clear()
    $script:Ui.OptionCombos = @()
    $provider = $script:Ui.Provider
    if (-not $provider) { return }

    $state = Get-GuiProviderState
    $options = @{ Voices = @(); Defaults = @{}; SupportsAdvanced = $false }
    $previousCursor = $script:Ui.Window.Cursor
    $script:Ui.Window.Cursor = [System.Windows.Input.Cursors]::Wait
    try { $options = $provider.GetVoiceOptions() } catch {
        Write-GuiLog "Could not load voice options for $($script:Ui.ProviderName): $($_.Exception.Message)" 'WARNING'
    } finally { $script:Ui.Window.Cursor = $previousCursor }

    foreach ($list in (Get-TTSVoiceOptionLists -VoiceOptions $options -Current $state.Voice)) {
        $label = New-Object System.Windows.Controls.Label
        $label.Content = "$($list.Label):"
        $label.Margin = New-Object System.Windows.Thickness(0, 0, 6, 0)
        $combo = New-Object System.Windows.Controls.ComboBox
        $combo.MinWidth = if ($list.Key -eq 'Voice') { 260 } else { 150 }
        $combo.Margin = New-Object System.Windows.Thickness(0, 0, 16, 0)
        $combo.IsEditable = ($list.Key -eq 'Voice')   # voice ids can be typed when the list is incomplete
        $combo.ToolTip = $list.Key
        Set-GuiComboItems -Combo $combo -Items $list.Items -Selected $list.Selected
        [void]$panel.Children.Add($label)
        [void]$panel.Children.Add($combo)
        $script:Ui.OptionCombos += @{ Key = $list.Key; Combo = $combo }
    }

    $choice = Get-TTSFormatChoice -VoiceOptions $options -SupportedFormats $provider.SupportedFormats -Preferred $script:Ui.Settings.Output.Format
    $script:Ui.FormatChoice = $choice
    Set-GuiComboItems -Combo $script:Ui.C.FileTypeSelect -Items $choice.Formats -Selected $choice.Selected
    $script:Ui.SupportsAdvanced = [bool]$options.SupportsAdvanced
    $script:Ui.C.AdvancedVoice.IsEnabled = $script:Ui.SupportsAdvanced
}

function Select-GuiProvider {
    param([string]$Name)
    if ($script:Ui.Provider) { Save-GuiVoiceSelections }
    $script:Ui.ProviderName = $Name
    $script:Ui.Provider = $null
    if ($Name) { $script:Ui.Provider = Get-TTSProvider -ProviderName $Name }
    Set-GuiIndicator $script:Ui.C.CredentialsStatus 'Not Connected' 'Bad'
    Set-GuiIndicator $script:Ui.C.APIStatus 'API: Not Tested' 'Bad'
    if (-not $script:Ui.Provider) {
        Write-GuiLog "Provider '$Name' is not available" 'ERROR'
        Update-GuiProviderStatus
        Update-GuiVoiceOptions
        return
    }
    $state = Get-GuiProviderState
    $script:Ui.Provider.Configuration = $state.Config.Clone()
    $script:Ui.Provider.VoiceOptions = $state.Voice.Clone()
    $script:Ui.Settings.SelectedProvider = $Name
    Update-GuiProviderStatus
    Update-GuiVoiceOptions
    Set-GuiStatus "Ready - $($script:Ui.Provider.DisplayName) selected"
}

function Save-GuiSettings {
    param([switch]$Quiet)
    try {
        Save-GuiVoiceSelections
        $script:Ui.Settings.Output.Directory = $script:Ui.C.OutputFile.Text
        $path = Save-TTSSettings -Settings $script:Ui.Settings -Path $script:Ui.SettingsPath
        if (-not $Quiet) { Write-GuiLog "Settings saved to $path" }
        if (-not (Test-TTSWindowsHost)) { Write-GuiLog 'API keys are not saved on this system (Windows is needed to encrypt them).' 'WARNING' }
    } catch {
        Write-GuiLog "Could not save settings: $($_.Exception.Message)" 'ERROR'
    }
}

function Test-TTSWindowsHost {
    return [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}

function Set-GuiSettings {
    param([hashtable]$Settings)
    $script:Ui.Settings = $Settings
    foreach ($warning in @($Settings.Warnings)) { if ($warning) { Write-GuiLog $warning 'WARNING' } }
    $script:Ui.C.OutputFile.Text = [string]$Settings.Output.Directory
    $script:Ui.Provider = $null

    $combo = $script:Ui.C.ProviderSelect
    $target = $null
    foreach ($item in $combo.Items) { if ($item.Tag -eq $Settings.SelectedProvider) { $target = $item } }
    if (-not $target -and $combo.Items.Count -gt 0) { $target = $combo.Items[0] }
    $script:Ui.Loading = $true
    try { $combo.SelectedItem = $target } finally { $script:Ui.Loading = $false }
    if ($target) { Select-GuiProvider -Name $target.Tag } else { Select-GuiProvider -Name $null }
}

function Invoke-GuiConfigure {
    $provider = $script:Ui.Provider
    if (-not $provider) { return }
    $state = Get-GuiProviderState
    $result = $provider.ShowConfigurationDialog($state.Config.Clone())
    if (-not $result.Success) {
        if ($result.Error) { Write-GuiLog "Configuration dialog failed: $($result.Error)" 'ERROR' }
        return
    }
    foreach ($key in @($result.Keys)) { if ($key -ne 'Success') { $state.Config[$key] = $result[$key] } }
    $provider.Configuration = $state.Config.Clone()
    Write-GuiLog "$($provider.DisplayName) configuration updated"
    Update-GuiProviderStatus
    Update-GuiVoiceOptions
    Set-GuiIndicator $script:Ui.C.CredentialsStatus 'Not Connected' 'Bad'
    Save-GuiSettings -Quiet
}

function Invoke-GuiConnect {
    $provider = $script:Ui.Provider
    if (-not $provider) { return }
    $validation = $provider.ValidateConfiguration($provider.Configuration)
    if (-not $validation.IsValid) {
        Write-GuiLog ("Configure $($provider.DisplayName) first: " + ($validation.Errors -join '; ')) 'WARNING'
        return
    }
    Set-GuiStatus "Testing $($provider.DisplayName) credentials..."
    $previousCursor = $script:Ui.Window.Cursor
    $script:Ui.Window.Cursor = [System.Windows.Input.Cursors]::Wait
    $ok = $false
    try { $ok = $provider.TestCredentials($provider.Configuration) } catch {
        Write-GuiLog "Credential test failed: $($_.Exception.Message)" 'ERROR'
    } finally { $script:Ui.Window.Cursor = $previousCursor }
    if ($ok) {
        Set-GuiIndicator $script:Ui.C.CredentialsStatus 'Connected' 'Good'
        Set-GuiIndicator $script:Ui.C.APIStatus 'API: OK' 'Good'
        Write-GuiLog "$($provider.DisplayName) credentials work"
        Set-GuiStatus "Connected to $($provider.DisplayName)"
        Update-GuiVoiceOptions   # a working key can unlock the full voice list
    } else {
        Set-GuiIndicator $script:Ui.C.CredentialsStatus 'Failed' 'Bad'
        Set-GuiIndicator $script:Ui.C.APIStatus 'API: Failed' 'Bad'
        Write-GuiLog "$($provider.DisplayName) rejected the credentials. Check the key and region in Configure." 'ERROR'
        Set-GuiStatus 'Credential test failed'
    }
}

function Invoke-GuiAdvanced {
    $provider = $script:Ui.Provider
    if (-not $provider) { return }
    Save-GuiVoiceSelections
    $state = Get-GuiProviderState
    $current = $state.Config.Clone()
    foreach ($key in $state.Voice.Keys) { $current[$key] = $state.Voice[$key] }
    $result = $provider.ShowAdvancedVoiceDialog($current)
    if (-not $result.Success) {
        if ($result.Error) { Write-GuiLog "Advanced voice dialog failed: $($result.Error)" 'ERROR' }
        return
    }
    foreach ($key in @($result.Keys)) { if ($key -ne 'Success') { $state.Voice[$key] = $result[$key] } }
    $provider.VoiceOptions = $state.Voice.Clone()
    Write-GuiLog "$($provider.DisplayName) voice options updated"
    Update-GuiVoiceOptions
}

function Invoke-GuiBrowseInput {
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Filter = 'CSV files (*.csv)|*.csv|All files (*.*)|*.*'
    $dialog.Title = 'Choose a CSV script (columns SCRIPT, FILENAME)'
    if ($dialog.ShowDialog($script:Ui.Window)) {
        $script:Ui.C.InputFile.Text = $dialog.FileName
        $script:Ui.C.BulkMode.IsChecked = $true
        Invoke-GuiCheckCsv
    }
}

function Invoke-GuiCheckCsv {
    $path = $script:Ui.C.InputFile.Text.Trim().Trim('"')
    if (-not $path) { Invoke-GuiBrowseInput; return }
    try {
        $rows = @(Import-TTSScript -Path $path)
        $bad = @($rows | Where-Object { $_.Error })
        Write-GuiLog "CSV loaded: $($rows.Count) row(s), $($rows.Count - $bad.Count) ready"
        foreach ($row in $bad) { Write-GuiLog "Row $($row.Row): $($row.Error)" 'WARNING' }
        $script:Ui.C.BulkMode.IsChecked = $true
        Set-GuiStatus "Bulk mode: $($rows.Count - $bad.Count) file(s) to generate"
    } catch {
        Write-GuiLog $_.Exception.Message 'ERROR'
    }
}

function Invoke-GuiBrowseOutput {
    if ($script:Ui.C.BulkMode.IsChecked) {
        Add-Type -AssemblyName System.Windows.Forms
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = 'Folder for the generated audio files'
        if ($script:Ui.C.OutputFile.Text -and (Test-Path -LiteralPath $script:Ui.C.OutputFile.Text -PathType Container)) { $dialog.SelectedPath = $script:Ui.C.OutputFile.Text }
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $script:Ui.C.OutputFile.Text = $dialog.SelectedPath }
        $dialog.Dispose()
        return
    }
    $format = Get-GuiComboValue $script:Ui.C.FileTypeSelect
    if (-not $format) { $format = 'mp3' }
    $extension = ConvertTo-TTSFileExtension $format
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Filter = "$($extension.ToUpperInvariant()) audio (*.$extension)|*.$extension"
    $dialog.FileName = "speech.$extension"
    if ($script:Ui.C.OutputFile.Text -and (Test-Path -LiteralPath $script:Ui.C.OutputFile.Text -PathType Container)) { $dialog.InitialDirectory = $script:Ui.C.OutputFile.Text }
    if ($dialog.ShowDialog($script:Ui.Window)) { $script:Ui.C.OutputFile.Text = $dialog.FileName }
}

function Set-GuiBusy {
    param([bool]$Busy)
    $c = $script:Ui.C
    $c.GenerateSpeech.IsEnabled = -not $Busy
    $c.CancelGeneration.IsEnabled = $Busy
    foreach ($name in @('ProviderSelect', 'Configure', 'Connect', 'AdvancedVoice', 'LoadConfig', 'ResetConfig', 'ImportCSV', 'BrowseInputButton', 'BrowseOutputButton', 'BulkMode', 'FileTypeSelect', 'VoiceOptionsPanel')) {
        $c[$name].IsEnabled = -not $Busy
    }
    if (-not $Busy) {
        Update-GuiProviderStatus
        $c.AdvancedVoice.IsEnabled = [bool]$script:Ui.SupportsAdvanced
    }
}

function Invoke-GuiGenerate {
    if ($script:Ui.Job) { return }
    $provider = $script:Ui.Provider
    if (-not $provider) { Write-GuiLog 'Select a provider first' 'WARNING'; return }
    $validation = $provider.ValidateConfiguration($provider.Configuration)
    if (-not $validation.IsValid) {
        Write-GuiLog ("Configure $($provider.DisplayName) first: " + ($validation.Errors -join '; ')) 'WARNING'
        return
    }
    Save-GuiVoiceSelections
    $c = $script:Ui.C
    $format = Get-GuiComboValue $c.FileTypeSelect
    if (-not $format) { $format = 'mp3' }
    $request = New-TTSGenerationRequest -BulkMode:([bool]$c.BulkMode.IsChecked) -InputFile $c.InputFile.Text -Output $c.OutputFile.Text -Text $c.TextInput.Text -Format $format
    if (@($request.Errors).Count -gt 0) {
        foreach ($problem in $request.Errors) { Write-GuiLog $problem 'WARNING' }
        Set-GuiStatus $request.Errors[0]
        return
    }

    $state = Get-GuiProviderState
    $options = $state.Voice.Clone()
    if ($script:Ui.FormatChoice -and $script:Ui.FormatChoice.PassToProvider) { $options.Format = $format }
    $entry = Get-AvailableProviders | Where-Object { $_.Name -eq $script:Ui.ProviderName } | Select-Object -First 1
    if (-not $entry -or -not $entry.ModulePath) { Write-GuiLog "Cannot find the module for $($script:Ui.ProviderName)" 'ERROR'; return }

    $jobs = @($request.Jobs)
    Write-GuiLog "Generating $($jobs.Count) file(s) with $($provider.DisplayName) into $($request.OutputDirectory)"
    $c.ProgressBar.Value = 0
    Set-GuiBusy $true
    try {
        $script:Ui.Job = Start-TTSGenerationJob -ProviderName $script:Ui.ProviderName -ProviderModulePath $entry.ModulePath `
            -Settings $state.Config.Clone() -Jobs $jobs -Options $options `
            -ExistingFiles ([string]$script:Ui.Settings.Output.ExistingFiles) -LogPath $script:Ui.LogPath
    } catch {
        Write-GuiLog "Could not start generation: $($_.Exception.Message)" 'ERROR'
        Set-GuiBusy $false
        return
    }
    $script:Ui.Timer.Start()
}

function Update-GuiGenerationProgress {
    $job = $script:Ui.Job
    if (-not $job) { $script:Ui.Timer.Stop(); return }
    $state = $job.State
    foreach ($message in (Receive-TTSStateMessages -State $state)) {
        Write-GuiLog -Message $message.Message -Level $message.Level -Time $message.Time -NoFile
    }
    $total = [Math]::Max(1, [int]$state.Total)
    $script:Ui.C.ProgressBar.Value = [Math]::Min(100, 100.0 * $state.Completed / $total)
    if ($state.Cancel -and -not $state.Done) { Set-GuiStatus 'Stopping after the current file...' }
    elseif ($state.Current) { Set-GuiStatus ("Generating {0} of {1}: {2}" -f ([Math]::Min($state.Completed + 1, $state.Total)), $state.Total, $state.Current) }

    if (-not $state.Done) { return }
    $script:Ui.Timer.Stop()
    $summary = Complete-TTSGenerationJob -Job $job -TimeoutSeconds 5
    foreach ($message in (Receive-TTSStateMessages -State $state)) {
        Write-GuiLog -Message $message.Message -Level $message.Level -Time $message.Time -NoFile
    }
    $script:Ui.Job = $null
    Set-GuiBusy $false
    if ($summary) {
        foreach ($failure in @($summary.Failures)) { Write-GuiLog "Row $($failure.Row) ($($failure.FileName)): $($failure.Error)" 'ERROR' -NoFile }
        $text = "$($summary.Succeeded) created, $($summary.Failed) failed, $($summary.Skipped) skipped"
        if ($summary.Cancelled) { $text = "Stopped: $text" } else { $text = "Done: $text" }
        Set-GuiStatus $text
        if ($summary.Succeeded -gt 0) { Set-GuiIndicator $script:Ui.C.APIStatus 'API: OK' 'Good' }
        elseif ($summary.Failed -gt 0) { Set-GuiIndicator $script:Ui.C.APIStatus 'API: Errors' 'Bad' }
    }
    $script:Ui.C.ProgressBar.Value = 100
}

function Invoke-GuiCancel {
    if ($script:Ui.Job) {
        Stop-TTSGenerationJob -Job $script:Ui.Job
        Write-GuiLog 'Cancelling: the current file will finish first' 'WARNING'
        Set-GuiStatus 'Stopping after the current file...'
    }
}

function Invoke-GuiLoad {
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Filter = 'Settings (*.json)|*.json'
    $dialog.Title = 'Load settings'
    if (-not $dialog.ShowDialog($script:Ui.Window)) { return }
    $settings = Read-TTSSettings -Path $dialog.FileName
    Set-GuiSettings -Settings $settings
    Write-GuiLog "Settings loaded from $($dialog.FileName)"
}

function Invoke-GuiReset {
    $answer = [System.Windows.MessageBox]::Show($script:Ui.Window,
        "Reset voice, output and file type choices to their defaults?`n`nAPI keys and provider configuration are kept.",
        'Reset settings', [System.Windows.MessageBoxButton]::OKCancel, [System.Windows.MessageBoxImage]::Question)
    if ($answer -ne [System.Windows.MessageBoxResult]::OK) { return }
    $fresh = New-TTSSettings
    $fresh.Providers = $script:Ui.Settings.Providers
    $fresh.SelectedProvider = $script:Ui.Settings.SelectedProvider
    $fresh.NeedsSave = $false
    $fresh.Warnings = @()
    $script:Ui.OptionCombos = @()
    Set-GuiSettings -Settings $fresh
    Write-GuiLog 'Voice and output settings reset to defaults'
}

function Invoke-GuiExportLog {
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Filter = 'Text files (*.txt)|*.txt'
    $dialog.FileName = 'tts-activity-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt'
    if ($dialog.ShowDialog($script:Ui.Window)) {
        [System.IO.File]::WriteAllText($dialog.FileName, $script:Ui.C.LogOutput.Text, (New-Object System.Text.UTF8Encoding($false)))
        Write-GuiLog "Activity log exported to $($dialog.FileName)"
    }
}

function Invoke-GuiAction {
    # Runs a handler and reports any error in the log instead of crashing the window
    param([scriptblock]$Action)
    try { & $Action } catch {
        Write-GuiLog "Unexpected error: $($_.Exception.Message)" 'ERROR'
        if (Get-Command -Name Add-ApplicationLog -ErrorAction SilentlyContinue) { Add-ApplicationLog -Module 'GUI' -Message $_.ScriptStackTrace -Level 'DEBUG' }
    }
}

function Show-TTSMainWindow {
    <#
    .SYNOPSIS
    Opens the main window and blocks until it is closed. Requires Windows, WPF and an STA thread.
    .PARAMETER SettingsPath
    Settings file (default: config.json next to StartTTS.ps1).
    .PARAMETER LogPath
    Application log used by background generation.
    #>
    param(
        [string]$SettingsPath = (Get-TTSSettingsPath),
        [string]$LogPath
    )
    if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'The window must run on an STA thread. Start PowerShell with -STA.' }
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

    $xamlPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'XAML/MainWindow.xaml'
    $reader = [System.Xml.XmlReader]::Create($xamlPath)
    try { $window = [Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Close() }

    $names = @('HeaderTitle', 'SaveConfig', 'LoadConfig', 'ResetConfig', 'ProviderSelect', 'Configure', 'Connect', 'ConfigurationStatus',
        'CredentialsStatus', 'VoiceOptionsPanel', 'AdvancedVoice', 'InputFile', 'BrowseInputButton', 'BulkMode', 'ImportCSV', 'OutputFile',
        'BrowseOutputButton', 'FileTypeSelect', 'TextInput', 'GenerateSpeech', 'CancelGeneration', 'ProgressBar', 'ProgressStatus',
        'APIStatus', 'LogOutput', 'ClearLog', 'ExportLog')
    $controls = @{}
    foreach ($name in $names) {
        $control = $window.FindName($name)
        if (-not $control) { throw "MainWindow.xaml has no control named $name" }
        $controls[$name] = $control
    }

    $script:Ui = @{
        Window       = $window
        C            = $controls
        Settings     = $null
        SettingsPath = $SettingsPath
        LogPath      = $LogPath
        Provider     = $null
        ProviderName = $null
        OptionCombos = @()
        FormatChoice = $null
        SupportsAdvanced = $false
        Job          = $null
        Loading      = $false
        Timer        = New-Object System.Windows.Threading.DispatcherTimer
    }
    $script:Ui.Timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $script:Ui.Timer.Add_Tick({ Invoke-GuiAction { Update-GuiGenerationProgress } })

    # Providers
    foreach ($row in (Get-AvailableProviders | Sort-Object DisplayName)) {
        if ($row.Status -ne 'Loaded') { Write-GuiLog "Provider $($row.Name) could not be loaded: $($row.Error)" 'ERROR'; continue }
        $item = New-Object System.Windows.Controls.ComboBoxItem
        $item.Content = $row.DisplayName
        $item.Tag = $row.Name
        $item.ToolTip = $row.Description
        [void]$controls.ProviderSelect.Items.Add($item)
    }

    $c = $controls
    $c.ProviderSelect.Add_SelectionChanged({
            if ($script:Ui.Loading -or -not $script:Ui.C.ProviderSelect.SelectedItem) { return }
            Invoke-GuiAction { Select-GuiProvider -Name $script:Ui.C.ProviderSelect.SelectedItem.Tag }
        })
    $c.Configure.Add_Click({ Invoke-GuiAction { Invoke-GuiConfigure } })
    $c.Connect.Add_Click({ Invoke-GuiAction { Invoke-GuiConnect } })
    $c.AdvancedVoice.Add_Click({ Invoke-GuiAction { Invoke-GuiAdvanced } })
    $c.BrowseInputButton.Add_Click({ Invoke-GuiAction { Invoke-GuiBrowseInput } })
    $c.ImportCSV.Add_Click({ Invoke-GuiAction { Invoke-GuiCheckCsv } })
    $c.BrowseOutputButton.Add_Click({ Invoke-GuiAction { Invoke-GuiBrowseOutput } })
    $c.BulkMode.Add_Checked({ $script:Ui.C.TextInput.IsEnabled = $false })
    $c.BulkMode.Add_Unchecked({ $script:Ui.C.TextInput.IsEnabled = $true })
    $c.GenerateSpeech.Add_Click({ Invoke-GuiAction { Invoke-GuiGenerate } })
    $c.CancelGeneration.Add_Click({ Invoke-GuiAction { Invoke-GuiCancel } })
    $c.SaveConfig.Add_Click({ Invoke-GuiAction { Save-GuiSettings } })
    $c.LoadConfig.Add_Click({ Invoke-GuiAction { Invoke-GuiLoad } })
    $c.ResetConfig.Add_Click({ Invoke-GuiAction { Invoke-GuiReset } })
    $c.ClearLog.Add_Click({ $script:Ui.C.LogOutput.Clear() })
    $c.ExportLog.Add_Click({ Invoke-GuiAction { Invoke-GuiExportLog } })

    $window.Add_PreviewKeyDown({
            $e = $args[1]
            $ctrl = ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne 0
            $key = $e.Key
            if ($key -eq [System.Windows.Input.Key]::F5 -or ($ctrl -and $key -eq [System.Windows.Input.Key]::R)) { Invoke-GuiAction { Invoke-GuiGenerate }; $e.Handled = $true }
            elseif ($ctrl -and $key -eq [System.Windows.Input.Key]::S) { Invoke-GuiAction { Save-GuiSettings }; $e.Handled = $true }
            elseif ($ctrl -and $key -eq [System.Windows.Input.Key]::O) { Invoke-GuiAction { Invoke-GuiBrowseInput }; $e.Handled = $true }
            elseif ($key -eq [System.Windows.Input.Key]::Escape -and $script:Ui.Job) { Invoke-GuiAction { Invoke-GuiCancel }; $e.Handled = $true }
        })

    $window.Add_Closing({
            $e = $args[1]
            if ($script:Ui.Job) {
                $answer = [System.Windows.MessageBox]::Show($script:Ui.Window, 'Generation is still running. Stop it and close?', 'Close',
                    [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
                if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { $e.Cancel = $true; return }
                Stop-TTSGenerationJob -Job $script:Ui.Job
                $script:Ui.Timer.Stop()
                [void](Complete-TTSGenerationJob -Job $script:Ui.Job -TimeoutSeconds 30)
                $script:Ui.Job = $null
            }
            Invoke-GuiAction { Save-GuiSettings -Quiet }
        })

    # Settings (upgrading older files and encrypting plain-text keys on first run)
    $settings = Read-TTSSettings -Path $SettingsPath
    Set-GuiSettings -Settings $settings
    if ($settings.NeedsSave -and (Test-TTSWindowsHost) -and (Test-Path -LiteralPath $SettingsPath)) {
        Save-GuiSettings -Quiet
        Write-GuiLog 'Settings file upgraded; API keys are now stored encrypted for your Windows account'
    }
    Write-GuiLog "Ready. $($c.ProviderSelect.Items.Count) provider(s) available."

    [void]$window.ShowDialog()
    $script:Ui.Timer.Stop()
    $script:Ui = $null
}

#endregion

Export-ModuleMember -Function @(
    'ConvertTo-TTSOptionKey',
    'Get-TTSVoiceOptionLists',
    'Get-TTSFormatChoice',
    'ConvertTo-TTSFileExtension',
    'New-TTSGenerationRequest',
    'Format-TTSLogLine',
    'Show-TTSMainWindow'
)
