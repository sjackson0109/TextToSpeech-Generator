# Logging Module for TextToSpeech Generator
# Provides structured logging with performance monitoring and log rotation

# Global variables for logging configuration
$script:LogFilePath = ""
$script:LogLevel = "INFO"
$script:MaxLogSize = 10MB
$script:MaxLogFiles = 5
$script:ConsoleOutput = $true

# Exact secret values registered at runtime (API keys loaded from settings) are always masked.
$script:SecretValues = New-Object 'System.Collections.Generic.HashSet[string]'

# Secrets that appear in common shapes: key=value, "ApiKey": "value", headers, bearer tokens, URL keys.
$script:SecretPatterns = @(
    @{ Pattern = '(?i)\b(bearer)\s+[A-Za-z0-9._~+/=-]{8,}'; Replacement = '$1 ***' }
    @{ Pattern = '(?i)([?&](?:key|api_key|apikey|token|access_token|X-Amz-Signature|X-Amz-Credential)=)[^&\s"'']+'; Replacement = '$1***' }
    @{ Pattern = '(?i)((?:api[-_]?key|secret(?:[-_]?access)?[-_]?key|access[-_]?token|auth[-_]?token|password|subscription[-_]key|xi-api-key|api-key|authorization)["'']?\s*[:=]\s*["'']?)(?!\*\*\*)([^"''\s,;&}]+)'; Replacement = '$1***' }
    @{ Pattern = '(Signature=)[0-9a-fA-F]{16,}'; Replacement = '$1***' }
)

function Register-LogSecret {
    <#
    .SYNOPSIS
    Masks this exact value in every later log entry. Values shorter than 6 characters are ignored.
    #>
    param([AllowEmptyString()][AllowNull()][string]$Value)
    if ([string]::IsNullOrEmpty($Value) -or $Value.Length -lt 6) { return }
    [void]$script:SecretValues.Add($Value)
}

function Protect-LogText {
    <#
    .SYNOPSIS
    Returns the text with registered secret values and secret-looking patterns replaced by ***.
    #>
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    foreach ($secret in $script:SecretValues) { $Text = $Text.Replace($secret, '***') }
    foreach ($rule in $script:SecretPatterns) { $Text = [regex]::Replace($Text, $rule.Pattern, $rule.Replacement) }
    return $Text
}

function New-LoggingSystem {
    <#
    .SYNOPSIS
    Initialises the logging system with configuration options
    
    .DESCRIPTION
    Sets up the logging system with specified configuration including log file path,
    log level, and rotation settings.
    #>
    param(
        [string]$LogPath = (Join-Path $PSScriptRoot "application.log"),
        [ValidateSet("DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL")][string]$Level = "INFO",
        [int64]$MaxSizeMB = 10,
        [int]$MaxFiles = 5,
        # Do not echo entries to the console (the caller shows its own output)
        [switch]$NoConsole
    )

    $script:ConsoleOutput = -not $NoConsole
    $script:LogFilePath = $LogPath
    $script:LogLevel = $Level
    $script:MaxLogSize = $MaxSizeMB * 1MB
    $script:MaxLogFiles = $MaxFiles
    
    # Create log directory if it doesn't exist
    $logDir = Split-Path $LogPath -Parent
    if ($logDir -and -not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    
    Add-ApplicationLog -Module "Logging" -Message "Logging system initialised - Path: $LogPath" -Level "INFO"
}

function Add-ApplicationLog {
    <#
    .SYNOPSIS
    Enhanced logging with structured format and performance metrics
    
    .DESCRIPTION
    Provides comprehensive logging with timestamps, levels, structured data,
    and optional performance tracking for debugging and monitoring.
    #>
    param(
        [Parameter(Mandatory=$true)][string]$Message,
        [ValidateSet("DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL")][string]$Level = "INFO",
        $Properties = @{},
        [string]$Module = "General"
    )
    # Coerce Properties to hashtable if not already
    if ($null -eq $Properties) {
        $Properties = @{}
    } elseif (-not ($Properties -is [hashtable])) {
        $Properties = @{ Value = $Properties }
    }
    
    # Check if we should log this level
    $levelPriority = @{
        "DEBUG" = 0
        "INFO" = 1 
        "WARNING" = 2
        "ERROR" = 3
        "CRITICAL" = 4
    }
    
    if ($levelPriority[$Level] -lt $levelPriority[$script:LogLevel]) {
        return
    }
    

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
    $processId = $PID
    $threadId = [Threading.Thread]::CurrentThread.ManagedThreadId

    # The caller names its module via -Module; fall back to the calling script's file name
    $moduleName = $Module
    if ([string]::IsNullOrWhiteSpace($moduleName) -or $moduleName -eq "General") {
        $callerScript = (Get-PSCallStack | Select-Object -Skip 1 -First 1).ScriptName
        $moduleName = if ($callerScript) { [System.IO.Path]::GetFileNameWithoutExtension($callerScript) } else { "General" }
    }

    # Recursively convert nested hashtables/arrays in $Properties to strings
    function Convert-FlatProperty($value) {
        if ($null -eq $value) { return $null }
        elseif ($value -is [hashtable]) {
            return ($value.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ", "
        } elseif ($value -is [array]) {
            return ($value | ForEach-Object { Convert-FlatProperty $_ }) -join ", "
        } else {
            return $value
        }
    }
    $Message = Protect-LogText $Message
    $flatProperties = @{}
    foreach ($key in $Properties.Keys) {
        $value = Convert-FlatProperty $Properties[$key]
        if ($value -is [string]) { $value = Protect-LogText $value }
        $flatProperties[$key] = $value
    }
    $logEntry = @{
        Timestamp = $timestamp
        Level = $Level
        category = $moduleName
        Message = $Message
        ProcessId = $processId
        ThreadId = $threadId
        Properties = $flatProperties
        MachineName = $env:COMPUTERNAME
        UserName = $env:USERNAME
    }

    # Format for console output
    $consoleEntry = "[$timestamp] [$Level] [$moduleName] $Message"
    if ($flatProperties.Count -gt 0) {
        $propsString = ($flatProperties.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ", "
        $consoleEntry += " | $propsString"
    }
    
    # colour-coded console output
    $colour = switch ($Level) {
        "DEBUG" { "Gray" }
        "INFO" { "White" }
        "WARNING" { "Yellow" }
        "ERROR" { "Red" }
        "CRITICAL" { "Magenta" }
    }
    if ($script:ConsoleOutput) { Write-Host $consoleEntry -ForegroundColor $colour }
    
    # Write to file log with structured format
    try {
        if ($script:LogFilePath -and -not [string]::IsNullOrWhiteSpace($script:LogFilePath)) {
            # Check for log rotation
            if (Test-Path $script:LogFilePath) {
                $logFile = Get-Item $script:LogFilePath
                if ($logFile.Length -gt $script:MaxLogSize) {
                    Start-LogRotation
                }
            }
            
            $jsonEntry = $logEntry | ConvertTo-Json -Compress
            # The window and the background generation write to the same file; retry briefly if it is busy
            for ($attempt = 1; $attempt -le 5; $attempt++) {
                try {
                    [System.IO.File]::AppendAllText($script:LogFilePath, $jsonEntry + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
                    break
                } catch [System.IO.IOException] {
                    if ($attempt -eq 5) { throw }
                    Start-Sleep -Milliseconds (20 * $attempt)
                }
            }
        }
    }
    catch {
        Write-Host "Failed to write to log file: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Add-PerformanceLog {
    <#
    .SYNOPSIS
    Logs performance metrics for operations
    #>
    param(
        [string]$Operation,
        [timespan]$Duration,
        [hashtable]$Metrics = @{}
    )
    
    $properties = @{
        Operation = $Operation
        DurationMs = $Duration.TotalMilliseconds
        DurationSeconds = [Math]::Round($Duration.TotalSeconds, 2)
    }
    
    # Add additional metrics
    foreach ($key in $Metrics.Keys) {
        $properties[$key] = $Metrics[$key]
    }
    
    Add-ApplicationLog -Module "Logging" -Message "Performance: $Operation completed in $([Math]::Round($Duration.TotalSeconds, 2))s" -Level "INFO" -Properties $properties
}

function Add-ErrorLog {
    <#
    .SYNOPSIS
    Enhanced error logging with exception details and context
    #>
    param(
        [string]$Operation,
        [System.Exception]$Exception,
        [hashtable]$Context = @{}
    )
    
    $properties = @{
        Operation = $Operation
        ExceptionType = $Exception.GetType().Name
        StackTrace = $Exception.StackTrace
        HResult = $Exception.HResult
    }
    
    # Add context information
    foreach ($key in $Context.Keys) {
        $properties["Context_$key"] = $Context[$key]
    }
    
    # Add system information for critical errors
    if ($Exception.GetType().Name -in @("OutOfMemoryException", "StackOverflowException")) {
        $properties["MemoryUsage"] = [System.GC]::GetTotalMemory($false)
        $properties["ProcessorCount"] = [Environment]::ProcessorCount
    }
    
    Add-ApplicationLog -Module "Logging" -Message "Error in $Operation`: $($Exception.Message)" -Level "ERROR" -Properties $properties
}

function Add-SecurityLog {
    <#
    .SYNOPSIS
    Logs security-related events with enhanced tracking
    #>
    param(
        [Parameter(Mandatory=$true)][string]$Event,
        [Parameter(Mandatory=$true)][string]$Action,
        [hashtable]$Details = @{}
    )
    
    $properties = @{
        SecurityEvent = $Event
        Action = $Action
        UserName = $env:USERNAME
        MachineName = $env:COMPUTERNAME
        ProcessId = $PID
    }
    
    # Add additional details
    foreach ($key in $Details.Keys) {
        $properties[$key] = $Details[$key]
    }
    
    Add-ApplicationLog -Module "Logging" -Message "Security: $Action - $Event" -Level "WARNING" -Properties $properties
}

function Start-LogRotation {
    <#
    .SYNOPSIS
    Rotates log files when they exceed maximum size
    #>
    try {
        if (-not (Test-Path $script:LogFilePath)) {
            return
        }
        
        $logDir = Split-Path $script:LogFilePath -Parent
        $logBaseName = [System.IO.Path]::GetFileNameWithoutExtension($script:LogFilePath)
        $logExtension = [System.IO.Path]::GetExtension($script:LogFilePath)
        
        # Rotate existing log files
        for ($i = $script:MaxLogFiles - 1; $i -gt 0; $i--) {
            $oldFile = Join-Path $logDir "$logBaseName.$i$logExtension"
            $newFile = Join-Path $logDir "$logBaseName.$($i + 1)$logExtension"
            
            if (Test-Path $oldFile) {
                if (Test-Path $newFile) {
                    Remove-Item $newFile -Force
                }
                Move-Item $oldFile $newFile
            }
        }
        
        # Move current log to .1
        $rotatedFile = Join-Path $logDir "$logBaseName.1$logExtension"
        Move-Item $script:LogFilePath $rotatedFile
        
    Add-ApplicationLog -Module "Logging" -Message "Log rotation completed - archived to $rotatedFile" -Level "INFO"
    }
    catch {
        Write-Host "Failed to rotate log files: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Show-LogStatistics {
    <#
    .SYNOPSIS
    Returns statistics about the logging system
    #>
    $stats = @{
        LogFilePath = $script:LogFilePath
        LogLevel = $script:LogLevel
        MaxLogSize = $script:MaxLogSize
        MaxLogFiles = $script:MaxLogFiles
    }
    
    if (Test-Path $script:LogFilePath) {
        $logFile = Get-Item $script:LogFilePath
        $stats.CurrentLogSize = $logFile.Length
        $stats.LastModified = $logFile.LastWriteTime
        
        # Count log entries by level (approximate)
        try {
            $content = Get-Content $script:LogFilePath -ErrorAction SilentlyContinue
            $stats.TotalEntries = $content.Count
            $stats.ErrorCount = ($content | Where-Object { $_ -match '"Level":"ERROR"' }).Count
            $stats.WarningCount = ($content | Where-Object { $_ -match '"Level":"WARNING"' }).Count
        }
        catch {
            $stats.TotalEntries = "Unknown"
            $stats.ErrorCount = "Unknown"
            $stats.WarningCount = "Unknown"
        }
    }
    
    return $stats
}

# Export functions
Export-ModuleMember -Function @(
    'New-LoggingSystem',
    'Register-LogSecret',
    'Protect-LogText',
    'Add-ApplicationLog',
    'Add-PerformanceLog',
    'Add-ErrorLog',
    'Add-SecurityLog',
    'Start-LogRotation',
    'Show-LogStatistics'
)