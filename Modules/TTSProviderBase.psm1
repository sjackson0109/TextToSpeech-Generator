# TTSProviderBase.psm1 - Shared contract and helpers for all TTS provider modules.
#
# Every provider module in ..\providers starts with:
#     using module ..\Modules\TTSProviderBase.psm1
# and defines one class deriving from [TTSProvider], plus a factory function
# New-<Name>TTSProviderInstance and Get-TTSProviderInfo.
#
# Compatible with Windows PowerShell 5.1 and PowerShell 7.

Set-StrictMode -Off

# ---------------------------------------------------------------------------
# Logging shim: use the application logger when it is loaded, stay silent otherwise
# ---------------------------------------------------------------------------
function Write-TTSProviderLog {
    param(
        [Parameter(Mandatory = $true)][string]$Provider,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Message,
        [ValidateSet('DEBUG', 'INFO', 'WARNING', 'ERROR', 'CRITICAL')][string]$Level = 'INFO'
    )
    if (Get-Command -Name Add-ApplicationLog -ErrorAction SilentlyContinue) {
        Add-ApplicationLog -Module $Provider -Message $Message -Level $Level
    } else {
        Write-Verbose "[$Level] [$Provider] $Message"
    }
}

# ---------------------------------------------------------------------------
# Text helpers
# ---------------------------------------------------------------------------
function ConvertTo-TTSXmlText {
    <#
    .SYNOPSIS
    Escapes text for safe inclusion in SSML / XML.
    #>
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    return [System.Security.SecurityElement]::Escape($Text)
}

function Split-TTSText {
    <#
    .SYNOPSIS
    Splits text into chunks no longer than MaxLength, preferring sentence, then clause,
    then word boundaries. Never returns an empty chunk.
    #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory = $true)][ValidateRange(10, 1000000)][int]$MaxLength
    )
    $remaining = $Text.Trim()
    $chunks = New-Object System.Collections.Generic.List[string]
    while ($remaining.Length -gt $MaxLength) {
        $window = $remaining.Substring(0, $MaxLength)
        $cut = -1
        foreach ($pattern in @('[.!?]["'')\]]*\s', '[;:,]\s', '\s')) {
            $found = [regex]::Matches($window, $pattern)
            if ($found.Count -gt 0) {
                $last = $found[$found.Count - 1]
                $candidate = $last.Index + $last.Length
                # Avoid tiny fragments: only accept a boundary in the second half of the window
                if ($candidate -ge [math]::Floor($MaxLength / 2)) { $cut = $candidate; break }
            }
        }
        if ($cut -le 0) { $cut = $MaxLength }
        $piece = $remaining.Substring(0, $cut).Trim()
        if ($piece) { $chunks.Add($piece) }
        $remaining = $remaining.Substring($cut).Trim()
    }
    if ($remaining) { $chunks.Add($remaining) }
    return $chunks.ToArray()
}

# ---------------------------------------------------------------------------
# HTTP helper with retry, consistent error details on PowerShell 5.1 and 7
# ---------------------------------------------------------------------------
class TTSProviderException : System.Exception {
    [int]$StatusCode
    [string]$Provider
    [string]$ResponseBody
    [bool]$IsTransient

    TTSProviderException([string]$provider, [string]$message, [int]$statusCode, [string]$responseBody, [bool]$isTransient) : base($message) {
        $this.Provider = $provider
        $this.StatusCode = $statusCode
        $this.ResponseBody = $responseBody
        $this.IsTransient = $isTransient
    }
}

function Get-TTSHttpErrorDetail {
    <#
    .SYNOPSIS
    Extracts HTTP status code and response body from an Invoke-WebRequest error record.
    #>
    param([Parameter(Mandatory = $true)][System.Management.Automation.ErrorRecord]$ErrorRecord)

    $status = 0
    $body = ''
    $response = $null
    if ($ErrorRecord.Exception.PSObject.Properties['Response']) { $response = $ErrorRecord.Exception.Response }
    if ($response) {
        try { $status = [int]$response.StatusCode } catch { $status = 0 }
    }
    if ($ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message) {
        $body = $ErrorRecord.ErrorDetails.Message
    } elseif ($response -and $response.PSObject.Methods['GetResponseStream']) {
        # Windows PowerShell 5.1 (HttpWebResponse)
        try {
            $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
            $body = $reader.ReadToEnd()
            $reader.Dispose()
        } catch { $body = '' }
    }
    return @{ StatusCode = $status; Body = $body }
}

function Invoke-TTSHttpRequest {
    <#
    .SYNOPSIS
    Sends an HTTP request for a provider, retrying transient failures (429, 5xx, timeouts).
    .OUTPUTS
    Hashtable: StatusCode, ContentType, Bytes (byte[]), Text (string), Json (object or $null)
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Provider,
        [Parameter(Mandatory = $true)][string]$Uri,
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        [hashtable]$Headers = @{},
        $Body = $null,
        [string]$ContentType = 'application/json',
        [ValidateRange(1, 600)][int]$TimeoutSec = 60,
        [ValidateRange(0, 10)][int]$MaxRetries = 3,
        [ValidateRange(0, 60000)][int]$InitialDelayMs = 1000
    )

    $attempt = 0
    while ($true) {
        $attempt++
        try {
            $params = @{
                Uri             = $Uri
                Method          = $Method
                Headers         = $Headers
                TimeoutSec      = $TimeoutSec
                UseBasicParsing = $true
                ErrorAction     = 'Stop'
            }
            if ($null -ne $Body) {
                $params.Body = $Body
                $params.ContentType = $ContentType
            }
            $response = Invoke-WebRequest @params

            $bytes = $null
            if ($response.PSObject.Properties['RawContentStream'] -and $response.RawContentStream) {
                $bytes = $response.RawContentStream.ToArray()
            } elseif ($response.Content -is [byte[]]) {
                $bytes = $response.Content
            } else {
                $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$response.Content)
            }
            $responseType = ''
            if ($response.Headers -and $response.Headers['Content-Type']) { $responseType = [string]($response.Headers['Content-Type'] | Select-Object -First 1) }
            $text = $null
            $json = $null
            if ($responseType -match 'json|text|xml') {
                $text = [System.Text.Encoding]::UTF8.GetString($bytes)
                if ($responseType -match 'json') {
                    try { $json = $text | ConvertFrom-Json } catch { $json = $null }
                }
            }
            return @{
                StatusCode  = [int]$response.StatusCode
                ContentType = $responseType
                Bytes       = $bytes
                Text        = $text
                Json        = $json
            }
        } catch {
            $detail = Get-TTSHttpErrorDetail -ErrorRecord $_
            $status = $detail.StatusCode
            $transient = ($status -eq 0) -or ($status -eq 408) -or ($status -eq 429) -or ($status -ge 500)
            $safeUri = ($Uri -replace '([?&](key|api_key|token)=)[^&]+', '$1***')
            $message = "$Provider request to $safeUri failed"
            if ($status) { $message += " with HTTP $status" }
            $message += ": $($_.Exception.Message)"
            if ($detail.Body) {
                $snippet = $detail.Body
                if ($snippet.Length -gt 500) { $snippet = $snippet.Substring(0, 500) + '...' }
                $message += " | Response: $snippet"
            }

            if ($transient -and $attempt -le $MaxRetries) {
                $delay = $InitialDelayMs * [math]::Pow(2, $attempt - 1)
                Write-TTSProviderLog -Provider $Provider -Level 'WARNING' -Message "$message (retry $attempt of $MaxRetries in $([int]$delay) ms)"
                if ($delay -gt 0) { Start-Sleep -Milliseconds ([int]$delay) }
                continue
            }
            throw [TTSProviderException]::new($Provider, $message, $status, $detail.Body, $transient)
        }
    }
}

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------
function Write-TTSAudioFile {
    <#
    .SYNOPSIS
    Writes audio bytes to a file atomically (temp file, then move), creating the folder if needed.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][byte[]]$Bytes
    )
    if ($Bytes.Length -eq 0) { throw "No audio data to write to '$Path'" }
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $directory = [System.IO.Path]::GetDirectoryName($fullPath)
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    $tempPath = "$fullPath.partial"
    [System.IO.File]::WriteAllBytes($tempPath, $Bytes)
    if (Test-Path -LiteralPath $fullPath) { Remove-Item -LiteralPath $fullPath -Force }
    Move-Item -LiteralPath $tempPath -Destination $fullPath -Force
    return $fullPath
}

function Join-TTSAudioChunks {
    <#
    .SYNOPSIS
    Joins audio chunks. MP3/OGG/raw PCM frames concatenate directly; WAV chunks are merged
    into a single RIFF file using the first chunk's format header.
    #>
    param(
        [Parameter(Mandatory = $true)][object[]]$Chunks,
        [string]$Format = 'mp3'
    )
    $list = @($Chunks | Where-Object { $null -ne $_ })
    if ($list.Count -eq 1) { return , ([byte[]]$list[0]) }

    $isWav = $Format -match 'wav|riff'
    if ($isWav) {
        $pcm = New-Object System.IO.MemoryStream
        $header = $null
        foreach ($chunk in $list) {
            [byte[]]$bytes = $chunk
            $dataOffset = Find-WavDataOffset -Bytes $bytes
            if ($dataOffset -lt 0) { throw 'Cannot merge WAV chunks: data section not found' }
            if ($null -eq $header) { $header = $bytes[0..($dataOffset - 1)] }
            $pcm.Write($bytes, $dataOffset + 8, $bytes.Length - $dataOffset - 8)
        }
        $data = $pcm.ToArray()
        $out = New-Object System.IO.MemoryStream
        $out.Write($header, 0, $header.Length)
        $out.Write([System.Text.Encoding]::ASCII.GetBytes('data'), 0, 4)
        $out.Write([BitConverter]::GetBytes([int]$data.Length), 0, 4)
        $out.Write($data, 0, $data.Length)
        [byte[]]$result = $out.ToArray()
        $riffSize = [BitConverter]::GetBytes([int]($result.Length - 8))
        [Array]::Copy($riffSize, 0, $result, 4, 4)
        return , $result
    }

    $stream = New-Object System.IO.MemoryStream
    foreach ($chunk in $list) {
        [byte[]]$bytes = $chunk
        $stream.Write($bytes, 0, $bytes.Length)
    }
    return , $stream.ToArray()
}

function Find-WavDataOffset {
    param([Parameter(Mandatory = $true)][byte[]]$Bytes)
    if ($Bytes.Length -lt 12 -or [System.Text.Encoding]::ASCII.GetString($Bytes, 0, 4) -ne 'RIFF') { return -1 }
    $offset = 12
    while ($offset + 8 -le $Bytes.Length) {
        $id = [System.Text.Encoding]::ASCII.GetString($Bytes, $offset, 4)
        $size = [BitConverter]::ToInt32($Bytes, $offset + 4)
        if ($id -eq 'data') { return $offset }
        $offset += 8 + $size + ($size % 2)
    }
    return -1
}

function Get-TTSXamlPath {
    <#
    .SYNOPSIS
    Resolves a dialog file in the repository's XAML folder.
    #>
    param([Parameter(Mandatory = $true)][string]$FileName)
    return Join-Path (Join-Path (Split-Path $PSScriptRoot -Parent) 'XAML') $FileName
}

function ConvertTo-TTSHashtable {
    <#
    .SYNOPSIS
    Converts a PSCustomObject (e.g. from ConvertFrom-Json) to a hashtable, one level deep.
    #>
    param($InputObject)
    if ($null -eq $InputObject) { return @{} }
    if ($InputObject -is [hashtable]) { return $InputObject.Clone() }
    $hash = @{}
    foreach ($property in $InputObject.PSObject.Properties) { $hash[$property.Name] = $property.Value }
    return $hash
}

# ---------------------------------------------------------------------------
# Generic XAML dialog driven by field definitions
# ---------------------------------------------------------------------------
function Show-TTSFieldDialog {
    <#
    .SYNOPSIS
    Shows a provider dialog from the XAML folder and binds its controls to field definitions.
    .DESCRIPTION
    Each field is a hashtable: Key, Control (x:Name in the XAML), Options (for combo boxes),
    Default. Controls are read/written according to their WPF type (TextBox, PasswordBox,
    ComboBox, Slider, CheckBox). The dialog must contain SaveButton and CancelButton.
    .OUTPUTS
    Hashtable of field values plus Success = $true, or @{ Success = $false } when cancelled.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Provider,
        [Parameter(Mandatory = $true)][string]$XamlFile,
        [Parameter(Mandatory = $true)][object[]]$Fields,
        [hashtable]$Current = @{}
    )
    try {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase -ErrorAction Stop
        $xamlPath = Get-TTSXamlPath -FileName $XamlFile
        if (-not (Test-Path -LiteralPath $xamlPath)) { throw "Dialog file not found: $xamlPath" }

        $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new((Get-Content -LiteralPath $xamlPath -Raw)))
        try { $window = [Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Close() }

        $bindings = @()
        foreach ($field in $Fields) {
            $control = $window.FindName($field.Control)
            if (-not $control) {
                Write-TTSProviderLog -Provider $Provider -Level 'DEBUG' -Message "Dialog $XamlFile has no control '$($field.Control)' for field '$($field.Key)'"
                continue
            }
            $value = $field.Default
            if ($Current -and $Current.ContainsKey($field.Key) -and $null -ne $Current[$field.Key] -and "$($Current[$field.Key])" -ne '') { $value = $Current[$field.Key] }
            Set-TTSControlValue -Control $control -Value $value -Options $field.Options
            $bindings += @{ Key = $field.Key; Control = $control }
        }

        $state = @{ Result = @{ Success = $false } }
        # GetNewClosure() detaches handlers from this module's scope, so pass the reader in explicitly
        $readControl = ${function:Get-TTSControlValue}
        $saveButton = $window.FindName('SaveButton')
        $cancelButton = $window.FindName('CancelButton')
        if ($saveButton) {
            $saveButton.Add_Click({
                    $result = @{ Success = $true }
                    foreach ($binding in $bindings) { $result[$binding.Key] = & $readControl -Control $binding.Control }
                    $state.Result = $result
                    $window.DialogResult = $true
                    $window.Close()
                }.GetNewClosure())
        }
        if ($cancelButton) {
            $cancelButton.Add_Click({
                    $window.DialogResult = $false
                    $window.Close()
                }.GetNewClosure())
        }
        [void]$window.ShowDialog()
        return $state.Result
    } catch {
        Write-TTSProviderLog -Provider $Provider -Level 'ERROR' -Message "Dialog $XamlFile failed: $($_.Exception.Message)"
        return @{ Success = $false; Error = $_.Exception.Message }
    }
}

function Set-TTSControlValue {
    param($Control, $Value, [object[]]$Options)
    $typeName = $Control.GetType().Name
    switch ($typeName) {
        'PasswordBox' { if ($null -ne $Value) { $Control.Password = [string]$Value } }
        'TextBox' { if ($null -ne $Value) { $Control.Text = [string]$Value } }
        'CheckBox' { $Control.IsChecked = [bool]$Value }
        'Slider' { if ($null -ne $Value -and "$Value" -ne '') { $Control.Value = [double]$Value } }
        'ComboBox' {
            if ($Options) {
                $Control.Items.Clear()
                foreach ($option in $Options) {
                    $item = New-Object System.Windows.Controls.ComboBoxItem
                    if ($option -is [hashtable]) { $item.Content = $option.Label; $item.Tag = $option.Value }
                    else { $item.Content = [string]$option; $item.Tag = [string]$option }
                    [void]$Control.Items.Add($item)
                }
            }
            $selected = $false
            foreach ($item in $Control.Items) {
                $tag = if ($item.PSObject.Properties['Tag'] -and $null -ne $item.Tag) { [string]$item.Tag } else { [string]$item.Content }
                if ($null -ne $Value -and $tag -eq [string]$Value) { $Control.SelectedItem = $item; $selected = $true; break }
            }
            if (-not $selected) {
                if ($Control.IsEditable -and $null -ne $Value) { $Control.Text = [string]$Value }
                elseif ($Control.Items.Count -gt 0 -and $Control.SelectedIndex -lt 0) { $Control.SelectedIndex = 0 }
            }
        }
    }
}

function Get-TTSControlValue {
    param($Control)
    switch ($Control.GetType().Name) {
        'PasswordBox' { return $Control.Password.Trim() }
        'TextBox' { return $Control.Text.Trim() }
        'CheckBox' { return [bool]$Control.IsChecked }
        'Slider' { return [math]::Round([double]$Control.Value, 2) }
        'ComboBox' {
            $item = $Control.SelectedItem
            if ($null -eq $item) { return $Control.Text }
            if ($item.PSObject.Properties['Tag'] -and $null -ne $item.Tag -and "$($item.Tag)" -ne '') { return [string]$item.Tag }
            if ($item.PSObject.Properties['Content']) { return [string]$item.Content }
            return [string]$item
        }
    }
    return $null
}

# ---------------------------------------------------------------------------
# Base provider class
# ---------------------------------------------------------------------------
class TTSProvider {
    # Canonical id: matches the provider's file name (e.g. 'Azure') and is the key used in config.json
    [string]$Name
    [string]$DisplayName
    [string]$Description
    [hashtable]$Configuration = @{}
    [hashtable]$VoiceOptions = @{}
    [int]$MaxTextLength = 3000
    [string[]]$SupportedFormats = @('mp3')
    [bool]$SupportsSSML = $false

    TTSProvider() {}

    [hashtable] GetProviderInfo() {
        return @{
            Name             = $this.Name
            DisplayName      = $this.DisplayName
            Description      = $this.Description
            MaxTextLength    = $this.MaxTextLength
            SupportedFormats = $this.SupportedFormats
            SupportsSSML     = $this.SupportsSSML
        }
    }

    # Kept for callers that ask for capabilities by the older name
    [hashtable] GetCapabilities() { return $this.GetProviderInfo() }

    # Fields shown in the configuration dialog: @{ Key; Control; Label; Required; Secret; Options; Default }
    [object[]] GetConfigurationFields() { return @() }

    # Fields shown in the advanced voice dialog
    [object[]] GetAdvancedFields() { return @() }

    [string] GetConfigDialogFile() { return "$($this.Name)ConfigDialog.xaml" }
    [string] GetAdvancedDialogFile() { return "$($this.Name)AdvancedVoiceDialog.xaml" }

    # Configuration keys that must be present before synthesis. Override when a provider needs more.
    [string[]] GetRequiredKeys() { return @('ApiKey') }

    [hashtable] ValidateConfiguration([hashtable]$config) {
        $errors = @()
        if ($null -eq $config) { $config = @{} }
        foreach ($key in $this.GetRequiredKeys()) {
            if ([string]::IsNullOrWhiteSpace([string]$config[$key])) { $errors += "$key is required" }
        }
        return @{ IsValid = ($errors.Count -eq 0); Errors = $errors }
    }

    # Override: performs a cheap authenticated call. Returns $true when the credentials work.
    [bool] TestCredentials([hashtable]$config) { return $this.ValidateConfiguration($config).IsValid }

    # Override: returns @{ Voices = @(...); Defaults = @{ Voices = '...' }; SupportsAdvanced = $bool }
    [hashtable] GetVoiceOptions() { return @{ Voices = @(); Defaults = @{}; SupportsAdvanced = ($this.GetAdvancedFields().Count -gt 0) } }

    [array] GetAvailableVoices() { return @($this.GetVoiceOptions().Voices) }

    # Override: synthesise ONE chunk (at most MaxTextLength characters) and return the audio bytes.
    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        throw [System.NotImplementedException]::new("$($this.Name) does not implement SynthesiseChunk")
    }

    # Merges configuration, selected voice options and per-call options (later wins).
    [hashtable] ResolveSettings([hashtable]$options) {
        $settings = @{}
        foreach ($source in @($this.Configuration, $this.VoiceOptions, $options)) {
            if ($null -eq $source) { continue }
            foreach ($key in @($source.Keys)) {
                if ($null -ne $source[$key] -and "$($source[$key])" -ne '') { $settings[$key] = $source[$key] }
            }
        }
        return $settings
    }

    # Synthesises text of any length to OutputPath. Never writes a partial or placeholder file.
    [hashtable] Synthesise([string]$text, [string]$outputPath, [hashtable]$options) {
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            if ([string]::IsNullOrWhiteSpace($text)) { throw 'Text is empty' }
            if ([string]::IsNullOrWhiteSpace($outputPath)) { throw 'Output path is empty' }
            $settings = $this.ResolveSettings($options)
            $validation = $this.ValidateConfiguration($settings)
            if (-not $validation.IsValid) { throw ("Configuration incomplete: " + ($validation.Errors -join '; ')) }

            $chunks = @(Split-TTSText -Text $text -MaxLength $this.MaxTextLength)
            $audio = @()
            $index = 0
            foreach ($chunk in $chunks) {
                $index++
                Write-TTSProviderLog -Provider $this.Name -Level 'DEBUG' -Message "Synthesising chunk $index of $($chunks.Count) ($($chunk.Length) characters)"
                [byte[]]$bytes = $this.SynthesiseChunk($chunk, $settings)
                if ($null -eq $bytes -or $bytes.Length -eq 0) { throw "Provider returned no audio for chunk $index" }
                $audio += , $bytes
            }
            $format = if ($settings.ContainsKey('Format')) { [string]$settings.Format } else { [System.IO.Path]::GetExtension($outputPath).TrimStart('.') }
            [byte[]]$joined = Join-TTSAudioChunks -Chunks $audio -Format $format
            $written = Write-TTSAudioFile -Path $outputPath -Bytes $joined
            $stopwatch.Stop()
            Write-TTSProviderLog -Provider $this.Name -Level 'INFO' -Message "Generated $written ($($joined.Length) bytes, $($chunks.Count) chunk(s), $([int]$stopwatch.Elapsed.TotalMilliseconds) ms)"
            return @{ Success = $true; OutputPath = $written; Bytes = $joined.Length; Chunks = $chunks.Count; DurationMs = [int]$stopwatch.Elapsed.TotalMilliseconds }
        } catch {
            $stopwatch.Stop()
            $message = $_.Exception.Message
            Write-TTSProviderLog -Provider $this.Name -Level 'ERROR' -Message "Synthesis failed: $message"
            $status = 0
            if ($_.Exception -is [TTSProviderException]) { $status = $_.Exception.StatusCode }
            return @{ Success = $false; OutputPath = $outputPath; Error = $message; StatusCode = $status }
        }
    }

    # Backwards-compatible entry point used by older GUI code
    [hashtable] ProcessTTS([string]$text, [string]$outputPath) {
        return $this.Synthesise($text, $outputPath, @{})
    }

    [hashtable] ShowConfigurationDialog([hashtable]$currentConfig) {
        return Show-TTSFieldDialog -Provider $this.Name -XamlFile $this.GetConfigDialogFile() -Fields $this.GetConfigurationFields() -Current $currentConfig
    }

    [hashtable] ShowAdvancedVoiceDialog([hashtable]$currentConfig) {
        return Show-TTSFieldDialog -Provider $this.Name -XamlFile $this.GetAdvancedDialogFile() -Fields $this.GetAdvancedFields() -Current $currentConfig
    }
}

Export-ModuleMember -Function @(
    'Write-TTSProviderLog',
    'ConvertTo-TTSXmlText',
    'Split-TTSText',
    'Get-TTSHttpErrorDetail',
    'Invoke-TTSHttpRequest',
    'Write-TTSAudioFile',
    'Join-TTSAudioChunks',
    'Find-WavDataOffset',
    'Get-TTSXamlPath',
    'ConvertTo-TTSHashtable',
    'Show-TTSFieldDialog',
    'Set-TTSControlValue',
    'Get-TTSControlValue'
)
