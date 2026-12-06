BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:Script = Join-Path $script:RepoRoot 'StartTTS.ps1'
    $script:Shell = (Get-Process -Id $PID).Path

    function Invoke-StartTTS {
        param([string[]]$Arguments)
        $output = & $script:Shell -NoProfile -NonInteractive -File $script:Script @Arguments 2>&1 | Out-String
        return @{ ExitCode = $LASTEXITCODE; Output = $output }
    }
}

Describe 'StartTTS.ps1 command line' {
    It 'reports every provider with -ValidateOnly' {
        $config = Join-Path $TestDrive 'config.json'
        $result = Invoke-StartTTS @('-ValidateOnly', '-ConfigPath', $config)
        $result.ExitCode | Should -Be 0
        foreach ($name in @('Azure', 'AWSPolly', 'ElevenLabs', 'GoogleCloud', 'MurfAI', 'OpenAI', 'Telnyx')) {
            $result.Output | Should -Match $name
        }
        $result.Output | Should -Match 'not configured'
    }

    It 'refuses to generate with an unconfigured provider' {
        $config = Join-Path $TestDrive 'empty.json'
        $result = Invoke-StartTTS @('-Provider', 'OpenAI', '-Text', 'Hello', '-OutputPath', (Join-Path $TestDrive 'a.mp3'), '-ConfigPath', $config)
        $result.ExitCode | Should -Be 2
        $result.Output | Should -Match 'not configured'
        Test-Path (Join-Path $TestDrive 'a.mp3') | Should -BeFalse
    }

    It 'rejects an unknown provider' {
        $result = Invoke-StartTTS @('-Provider', 'Nope', '-Text', 'Hello', '-ConfigPath', (Join-Path $TestDrive 'none.json'))
        $result.ExitCode | Should -Be 2
        $result.Output | Should -Match 'Unknown provider'
    }
}
