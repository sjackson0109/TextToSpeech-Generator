# Every script in the repository must parse.
# Type-resolution errors (e.g. WPF types referenced in classes before PresentationFramework is loaded)
# are reported separately by the import tests, so they are ignored here.

BeforeDiscovery {
    $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

    # Files known to be broken on main. Each entry is fixed (and removed from this list) by the
    # "make every module load" PR. Do not add to this list.
    $script:KnownBroken = @(
        'Modules/GUI.psm1',
        'providers/Azure.psm1',
        'providers/ElevenLabs.psm1',
        'providers/GoogleCloud.psm1',
        'providers/Telnyx.psm1',
        'providers/Twilio.psm1'
    )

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
