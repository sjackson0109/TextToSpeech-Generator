BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\Modules\Logging.psm1') -Force

    function Get-LogEntries {
        param([string]$Path)
        if (-not (Test-Path $Path)) { return @() }
        Get-Content -Path $Path | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json }
    }
}

Describe 'Logging' {
    BeforeEach {
        $script:LogPath = Join-Path $TestDrive ("app-{0}.log" -f [guid]::NewGuid())
        New-LoggingSystem -LogPath $script:LogPath -Level 'DEBUG' -MaxSizeMB 10 -MaxFiles 3 6>$null
    }

    It 'New-LoggingSystem initialises without throwing and records its own start' {
        { New-LoggingSystem -LogPath $script:LogPath -Level 'INFO' 6>$null } | Should -Not -Throw
        (Get-LogEntries $script:LogPath).Message | Should -Contain "Logging system initialised - Path: $($script:LogPath)"
    }

    It 'creates the log directory when it does not exist' {
        $nested = Join-Path $TestDrive 'nested\deeper\app.log'
        New-LoggingSystem -LogPath $nested -Level 'INFO' 6>$null
        Test-Path $nested | Should -BeTrue
    }

    It 'writes one JSON entry per call with level, message and module' {
        Add-ApplicationLog -Module 'UnitTest' -Message 'hello world' -Level 'INFO' 6>$null
        $entry = Get-LogEntries $script:LogPath | Where-Object Message -eq 'hello world'
        $entry | Should -Not -BeNullOrEmpty
        $entry.Level | Should -Be 'INFO'
        $entry.category | Should -Be 'UnitTest'
        $entry.Timestamp | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}$'
    }

    It 'filters out entries below the configured level' {
        New-LoggingSystem -LogPath $script:LogPath -Level 'WARNING' 6>$null
        Add-ApplicationLog -Module 'UnitTest' -Message 'too detailed' -Level 'DEBUG' 6>$null
        Add-ApplicationLog -Module 'UnitTest' -Message 'important' -Level 'ERROR' 6>$null
        $messages = (Get-LogEntries $script:LogPath).Message
        $messages | Should -Contain 'important'
        $messages | Should -Not -Contain 'too detailed'
    }

    It 'flattens nested properties into the entry' {
        Add-ApplicationLog -Module 'UnitTest' -Message 'with props' -Properties @{ Count = 3; Nested = @{ A = 1 } } 6>$null
        $entry = Get-LogEntries $script:LogPath | Where-Object Message -eq 'with props'
        $entry.Properties.Count | Should -Be 3
        $entry.Properties.Nested | Should -Be 'A=1'
    }

    It 'rejects an unknown level' {
        { Add-ApplicationLog -Message 'x' -Level 'VERBOSE' 6>$null } | Should -Throw
    }

    It 'rotates the log once it exceeds the size limit' {
        New-LoggingSystem -LogPath $script:LogPath -Level 'INFO' -MaxSizeMB 0 -MaxFiles 3 6>$null
        1..3 | ForEach-Object { Add-ApplicationLog -Module 'UnitTest' -Message "entry $_" 6>$null }
        $rotated = Join-Path (Split-Path $script:LogPath) ("{0}.1.log" -f [IO.Path]::GetFileNameWithoutExtension($script:LogPath))
        Test-Path $rotated | Should -BeTrue
    }

    It 'Add-ErrorLog records the exception type and operation' {
        Add-ErrorLog -Operation 'Synthesis' -Exception ([System.InvalidOperationException]::new('boom')) 6>$null
        $entry = Get-LogEntries $script:LogPath | Where-Object Level -eq 'ERROR' | Select-Object -Last 1
        $entry.Message | Should -Be 'Error in Synthesis: boom'
        $entry.Properties.ExceptionType | Should -Be 'InvalidOperationException'
    }
}

Describe 'Secret redaction' {
    BeforeEach {
        $script:LogPath = Join-Path $TestDrive ("redact-{0}.log" -f [guid]::NewGuid())
        New-LoggingSystem -LogPath $script:LogPath -Level 'DEBUG' -NoConsole
    }

    It 'masks <Name>' -ForEach @(
        @{ Name = 'a JSON api key'; Text = '{"ApiKey": "sk-abcdef1234567890"}'; Secret = 'sk-abcdef1234567890' }
        @{ Name = 'a key=value pair'; Text = 'SecretAccessKey=wJalrXUtnFEMIabc123'; Secret = 'wJalrXUtnFEMIabc123' }
        @{ Name = 'a URL key'; Text = 'GET https://texttospeech.googleapis.com/v1/voices?key=AIzaSyA1234567890'; Secret = 'AIzaSyA1234567890' }
        @{ Name = 'a bearer token'; Text = 'Authorization: Bearer KEY0123456789abcdef'; Secret = 'KEY0123456789abcdef' }
        @{ Name = 'an Azure header'; Text = 'Ocp-Apim-Subscription-Key: 0123456789abcdef0123'; Secret = '0123456789abcdef0123' }
        @{ Name = 'an ElevenLabs header'; Text = 'xi-api-key=el_0123456789abcdef'; Secret = 'el_0123456789abcdef' }
        @{ Name = 'an AWS signature'; Text = 'Credential=AKIA/20250101, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31'; Secret = '5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31' }
    ) {
        $masked = Protect-LogText $Text
        $masked | Should -Not -Match ([regex]::Escape($Secret))
        $masked | Should -Match '\*\*\*'
    }

    It 'leaves ordinary messages alone' {
        Protect-LogText 'ApiKey is required' | Should -Be 'ApiKey is required'
        Protect-LogText 'Generated C:\Audio\token.mp3 (2048 bytes)' | Should -Be 'Generated C:\Audio\token.mp3 (2048 bytes)'
    }

    It 'masks registered secret values anywhere in the message and properties' {
        Register-LogSecret -Value 'plain-secret-value-123'
        Add-ApplicationLog -Module 'UnitTest' -Message 'request failed for plain-secret-value-123' -Properties @{ Body = 'echo plain-secret-value-123' }
        $raw = Get-Content -LiteralPath $script:LogPath -Raw
        $raw | Should -Not -Match 'plain-secret-value-123'
        $raw | Should -Match 'request failed for \*\*\*'
    }

    It 'ignores very short values so normal words are not masked' {
        Register-LogSecret -Value 'abc'
        Protect-LogText 'abc def' | Should -Be 'abc def'
    }

    It 'does not write to the console with -NoConsole' {
        $output = & { Add-ApplicationLog -Module 'UnitTest' -Message 'quiet' } 6>&1
        $output | Should -BeNullOrEmpty
    }
}
