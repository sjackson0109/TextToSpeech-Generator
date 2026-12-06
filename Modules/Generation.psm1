# Generation.psm1 - turns text or a CSV script into audio files using a provider.
#
# Pure logic (no WPF): used by the GUI, by scripts, and by tests.
#   Import-TTSScript       read and validate a bulk CSV (SCRIPT, FILENAME)
#   New-TTSJobList         build output paths for single or bulk jobs
#   Invoke-TTSBatch        run jobs one by one, reporting progress through a shared state object
#   Start-TTSGenerationJob run Invoke-TTSBatch in a background runspace (keeps the GUI responsive)

$script:ReservedNames = @('CON', 'PRN', 'AUX', 'NUL', 'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
    'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9')

function ConvertTo-SafeFileName {
    <#
    .SYNOPSIS
    Makes a string safe to use as a Windows file name (no extension added).
    #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Name,
        [string]$Fallback = 'output'
    )
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() + [char[]]'<>:"/\|?*'
    $builder = New-Object System.Text.StringBuilder
    foreach ($c in $Name.ToCharArray()) {
        if ($invalid -contains $c -or [int]$c -lt 32) { [void]$builder.Append('_') } else { [void]$builder.Append($c) }
    }
    $safe = $builder.ToString() -replace '\s+', ' ' -replace '_{2,}', '_'
    $safe = $safe.Trim().TrimEnd('.', ' ')
    if ($safe.Length -gt 150) { $safe = $safe.Substring(0, 150).TrimEnd('.', ' ') }
    if ([string]::IsNullOrWhiteSpace($safe) -or $safe -match '^[._ ]+$') { $safe = $Fallback }
    if ($script:ReservedNames -contains ($safe.Split('.')[0]).ToUpperInvariant()) { $safe = "_$safe" }
    return $safe
}

function Import-TTSScript {
    <#
    .SYNOPSIS
    Reads a bulk CSV. Required columns: SCRIPT (text) and FILENAME (output name, no extension).
    Column names are case-insensitive; TEXT is accepted for SCRIPT and FILE/NAME for FILENAME.
    .OUTPUTS
    One object per data row: Row, Text, FileName, Error (null when the row is usable).
    #>
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "CSV file not found: $Path" }
    $rows = @(Import-Csv -LiteralPath $Path -Encoding UTF8)
    if ($rows.Count -eq 0) { throw "CSV file has no data rows: $Path" }

    $columns = @($rows[0].PSObject.Properties.Name)
    $textColumn = $columns | Where-Object { $_.Trim() -in @('SCRIPT', 'TEXT') } | Select-Object -First 1
    $nameColumn = $columns | Where-Object { $_.Trim() -in @('FILENAME', 'FILE', 'NAME') } | Select-Object -First 1
    if (-not $textColumn) { throw "CSV must have a SCRIPT column. Found: $($columns -join ', ')" }
    if (-not $nameColumn) { throw "CSV must have a FILENAME column. Found: $($columns -join ', ')" }

    $rowNumber = 1   # header is row 1
    foreach ($row in $rows) {
        $rowNumber++
        $text = [string]$row.$textColumn
        $name = [string]$row.$nameColumn
        $problem = $null
        if ([string]::IsNullOrWhiteSpace($text)) { $problem = 'SCRIPT is empty' }
        elseif ([string]::IsNullOrWhiteSpace($name)) { $problem = 'FILENAME is empty' }
        [PSCustomObject]@{
            Row      = $rowNumber
            Text     = $text.Trim()
            FileName = $name.Trim()
            Error    = $problem
        }
    }
}

function New-TTSJobList {
    <#
    .SYNOPSIS
    Builds generation jobs with safe, unique output paths.
    .PARAMETER Rows
    Objects with Text and FileName (from Import-TTSScript). Rows with an Error are returned as failed jobs.
    .PARAMETER OutputDirectory
    Folder for bulk output.
    .PARAMETER Extension
    File extension without the dot (mp3, wav, ogg ...).
    #>
    param(
        [Parameter(Mandatory = $true)][object[]]$Rows,
        [Parameter(Mandatory = $true)][string]$OutputDirectory,
        [string]$Extension = 'mp3'
    )
    $extension = $Extension.TrimStart('.').ToLowerInvariant()
    $used = @{}
    $jobs = @()
    $index = 0
    foreach ($row in $Rows) {
        $index++
        $rowNumber = if ($row.PSObject.Properties['Row'] -and $row.Row) { $row.Row } else { $index }
        $base = ConvertTo-SafeFileName -Name ([string]$row.FileName) -Fallback "row_$rowNumber"
        # Drop an extension the user already typed, e.g. "welcome.mp3"
        if ($base.ToLowerInvariant().EndsWith(".$extension")) { $base = $base.Substring(0, $base.Length - $extension.Length - 1) }
        $candidate = $base
        $suffix = 2
        while ($used.ContainsKey($candidate.ToLowerInvariant())) { $candidate = "${base}_$suffix"; $suffix++ }
        $used[$candidate.ToLowerInvariant()] = $true
        $rowError = $null
        if ($row.PSObject.Properties['Error']) { $rowError = $row.Error }
        $jobs += [PSCustomObject]@{
            Row        = $rowNumber
            Text       = [string]$row.Text
            FileName   = "$candidate.$extension"
            OutputPath = Join-Path $OutputDirectory "$candidate.$extension"
            Error      = $rowError
        }
    }
    return $jobs
}

function New-TTSGenerationState {
    <#
    .SYNOPSIS
    Creates the thread-safe state object shared between a running batch and its observer.
    #>
    param([int]$Total = 0)
    return [hashtable]::Synchronized(@{
            Total     = $Total
            Completed = 0
            Succeeded = 0
            Failed    = 0
            Skipped   = 0
            Current   = ''
            Cancel    = $false
            Done      = $false
            Messages  = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
            Summary   = $null
        })
}

function Add-TTSStateMessage {
    param($State, [string]$Level, [string]$Message)
    if (Get-Command -Name Protect-LogText -ErrorAction SilentlyContinue) { $Message = Protect-LogText $Message }
    if ($State) { [void]$State.Messages.Add([PSCustomObject]@{ Level = $Level; Message = $Message; Time = Get-Date }) }
    if (Get-Command -Name Add-ApplicationLog -ErrorAction SilentlyContinue) { Add-ApplicationLog -Module 'Generation' -Message $Message -Level $Level }
}

function Invoke-TTSBatch {
    <#
    .SYNOPSIS
    Runs generation jobs with a provider. Stops early when State.Cancel is set.
    .PARAMETER ExistingFiles
    Overwrite (default) replaces files; Skip leaves existing files untouched.
    .OUTPUTS
    Summary hashtable: Total, Succeeded, Failed, Skipped, Cancelled, Failures (Row, FileName, Error), DurationSeconds.
    #>
    param(
        [Parameter(Mandatory = $true)]$Provider,
        [Parameter(Mandatory = $true)][object[]]$Jobs,
        [hashtable]$Options = @{},
        [ValidateSet('Overwrite', 'Skip')][string]$ExistingFiles = 'Overwrite',
        $State = $null
    )
    if (-not $State) { $State = New-TTSGenerationState -Total $Jobs.Count }
    $State.Total = $Jobs.Count
    $failures = New-Object System.Collections.ArrayList
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $cancelled = $false

    foreach ($job in $Jobs) {
        if ($State.Cancel) { $cancelled = $true; break }
        $State.Current = $job.FileName
        if ($job.Error) {
            $State.Failed++
            [void]$failures.Add([PSCustomObject]@{ Row = $job.Row; FileName = $job.FileName; Error = $job.Error })
            Add-TTSStateMessage -State $State -Level 'WARNING' -Message "Row $($job.Row) not generated: $($job.Error)"
        } elseif ($ExistingFiles -eq 'Skip' -and (Test-Path -LiteralPath $job.OutputPath)) {
            $State.Skipped++
            Add-TTSStateMessage -State $State -Level 'INFO' -Message "Skipped $($job.FileName): file already exists"
        } else {
            $result = $Provider.Synthesise($job.Text, $job.OutputPath, $Options)
            if ($result.Success) {
                $State.Succeeded++
                Add-TTSStateMessage -State $State -Level 'INFO' -Message "Created $($job.FileName)"
            } else {
                $State.Failed++
                [void]$failures.Add([PSCustomObject]@{ Row = $job.Row; FileName = $job.FileName; Error = $result.Error })
                Add-TTSStateMessage -State $State -Level 'ERROR' -Message "Failed $($job.FileName): $($result.Error)"
                # Stop early on authentication or quota errors: every remaining row would fail the same way
                if ($result.StatusCode -in @(401, 402, 403)) {
                    Add-TTSStateMessage -State $State -Level 'ERROR' -Message 'Stopping: the provider rejected the credentials or the account has no quota left'
                    $State.Completed++
                    $cancelled = $true
                    break
                }
            }
        }
        $State.Completed++
    }
    $stopwatch.Stop()

    $summary = @{
        Total           = $Jobs.Count
        Succeeded       = $State.Succeeded
        Failed          = $State.Failed
        Skipped         = $State.Skipped
        Cancelled       = $cancelled
        Failures        = @($failures)
        DurationSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
    }
    $State.Summary = $summary
    $State.Current = ''
    $State.Done = $true
    $verb = if ($cancelled) { 'stopped' } else { 'finished' }
    Add-TTSStateMessage -State $State -Level 'INFO' -Message "Generation $verb in $($summary.DurationSeconds)s: $($summary.Succeeded) created, $($summary.Failed) failed, $($summary.Skipped) skipped"
    return $summary
}

function Start-TTSGenerationJob {
    <#
    .SYNOPSIS
    Runs Invoke-TTSBatch in a background runspace with its own copy of the provider.
    .OUTPUTS
    Handle with State (poll it), PowerShell and AsyncResult. Pass it to Complete-TTSGenerationJob when State.Done.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ProviderName,
        [Parameter(Mandatory = $true)][string]$ProviderModulePath,
        [hashtable]$Settings = @{},
        [Parameter(Mandatory = $true)][object[]]$Jobs,
        [hashtable]$Options = @{},
        [ValidateSet('Overwrite', 'Skip')][string]$ExistingFiles = 'Overwrite',
        [string]$LogPath
    )
    $state = New-TTSGenerationState -Total $Jobs.Count
    $modulesRoot = $PSScriptRoot

    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.ApartmentState = 'STA'
    $runspace.ThreadOptions = 'ReuseThread'
    $runspace.Open()

    $powershell = [powershell]::Create()
    $powershell.Runspace = $runspace
    [void]$powershell.AddScript({
            param($ModulesRoot, $ProviderName, $ProviderModulePath, $Settings, $Jobs, $Options, $ExistingFiles, $LogPath, $State)
            try {
                Import-Module (Join-Path $ModulesRoot 'Logging.psm1') -Force
                if ($LogPath) { New-LoggingSystem -LogPath $LogPath -Level 'INFO' -NoConsole }
                foreach ($key in @($Settings.Keys)) {
                    if ($key -match '(?i)(apikey|api_key|secret|token|password)' -and $Settings[$key] -is [string]) { Register-LogSecret -Value $Settings[$key] }
                }
                Import-Module (Join-Path $ModulesRoot 'Generation.psm1') -Force
                $module = Import-Module $ProviderModulePath -Force -PassThru
                $factory = $module.ExportedFunctions["New-$($ProviderName)TTSProviderInstance"]
                if (-not $factory) { throw "Provider $ProviderName has no factory function" }
                $provider = & $factory -Config $Settings
                Invoke-TTSBatch -Provider $provider -Jobs $Jobs -Options $Options -ExistingFiles $ExistingFiles -State $State 6>$null | Out-Null
            } catch {
                [void]$State.Messages.Add([PSCustomObject]@{ Level = 'ERROR'; Message = "Generation failed to start: $($_.Exception.Message)"; Time = Get-Date })
                $State.Summary = @{ Total = $Jobs.Count; Succeeded = 0; Failed = $Jobs.Count; Skipped = 0; Cancelled = $true; Failures = @(); DurationSeconds = 0 }
                $State.Done = $true
            }
        }).AddArgument($modulesRoot).AddArgument($ProviderName).AddArgument($ProviderModulePath).AddArgument($Settings).AddArgument($Jobs).AddArgument($Options).AddArgument($ExistingFiles).AddArgument($LogPath).AddArgument($state)

    $async = $powershell.BeginInvoke()
    return [PSCustomObject]@{ State = $state; PowerShell = $powershell; AsyncResult = $async; Runspace = $runspace }
}

function Stop-TTSGenerationJob {
    <#
    .SYNOPSIS
    Asks a running job to stop after the current item.
    #>
    param([Parameter(Mandatory = $true)]$Job)
    $Job.State.Cancel = $true
}

function Complete-TTSGenerationJob {
    <#
    .SYNOPSIS
    Waits for a job, releases its runspace and returns the summary.
    #>
    param([Parameter(Mandatory = $true)]$Job, [int]$TimeoutSeconds = 0)
    if ($TimeoutSeconds -gt 0) {
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while (-not $Job.AsyncResult.IsCompleted -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 50 }
    }
    try {
        if ($Job.AsyncResult.IsCompleted) { [void]$Job.PowerShell.EndInvoke($Job.AsyncResult) }
        foreach ($record in $Job.PowerShell.Streams.Error) {
            [void]$Job.State.Messages.Add([PSCustomObject]@{ Level = 'ERROR'; Message = $record.ToString(); Time = Get-Date })
        }
    } finally {
        if ($Job.AsyncResult.IsCompleted) {
            $Job.PowerShell.Dispose()
            $Job.Runspace.Dispose()
        }
    }
    return $Job.State.Summary
}

function Receive-TTSStateMessages {
    <#
    .SYNOPSIS
    Removes and returns the messages queued on a generation state.
    #>
    param([Parameter(Mandatory = $true)]$State)
    $items = @()
    [System.Threading.Monitor]::Enter($State.Messages.SyncRoot)
    try {
        $items = @($State.Messages.ToArray())
        $State.Messages.Clear()
    } finally { [System.Threading.Monitor]::Exit($State.Messages.SyncRoot) }
    return $items
}

Export-ModuleMember -Function @(
    'ConvertTo-SafeFileName',
    'Import-TTSScript',
    'New-TTSJobList',
    'New-TTSGenerationState',
    'Invoke-TTSBatch',
    'Start-TTSGenerationJob',
    'Stop-TTSGenerationJob',
    'Complete-TTSGenerationJob',
    'Receive-TTSStateMessages'
)
