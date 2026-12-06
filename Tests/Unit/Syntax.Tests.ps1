# Every script in the repository must parse.
# Type-resolution errors (e.g. WPF types referenced in classes before PresentationFramework is loaded)
# are reported separately by the import tests, so they are ignored here.

BeforeDiscovery {
    $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

    # Add a path here only as a temporary, tracked exception.
    $script:KnownBroken = @()

    $script:ScriptFiles = Get-ChildItem -Path $repoRoot -Recurse -Include *.ps1, *.psm1, *.psd1 -File |
        Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' } |
        ForEach-Object {
            $relative = $_.FullName.Substring($repoRoot.Length + 1) -replace '\\', '/'
            @{ Path = $_.FullName; Name = $relative; KnownBroken = ($script:KnownBroken -contains $relative) }
        }
}

Describe 'Script syntax' {
    It '<Name> parses without syntax errors' -ForEach $script:ScriptFiles {
        if ($KnownBroken) {
            Set-ItResult -Skipped -Because 'known parse failure, tracked for the module-loading fix'
            return
        }
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $syntaxErrors = @($errors | Where-Object { $_.ErrorId -ne 'TypeNotFound' })
        $messages = $syntaxErrors | ForEach-Object { "line $($_.Extent.StartLineNumber): $($_.Message)" }
        $messages | Should -BeNullOrEmpty
    }
}

Describe 'Script encoding' {
    # Windows PowerShell 5.1 reads BOM-less files as ANSI, which corrupts non-ASCII characters
    # (for example the tick and cross symbols used in the GUI) and can break parsing.
    It '<Name> has a UTF-8 BOM if it contains non-ASCII characters' -ForEach $script:ScriptFiles {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $hasNonAscii = @($bytes | Where-Object { $_ -gt 0x7F }).Count -gt 0
        if ($hasNonAscii) { $hasBom | Should -BeTrue -Because 'non-ASCII scripts need a BOM to load correctly on Windows PowerShell 5.1' }
    }
}
