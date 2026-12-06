BeforeDiscovery {
    # -Skip is evaluated during discovery, before BeforeAll runs
    $script:IsWindowsHost = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}

BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $script:RepoRoot 'Modules/Settings.psm1') -Force
    $script:IsWindowsHost = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}

Describe 'Resolve-TTSProviderName' {
    It 'maps <Name> to <Expected>' -ForEach @(
        @{ Name = 'Microsoft Azure'; Expected = 'Azure' }
        @{ Name = 'AWS Polly'; Expected = 'AWSPolly' }
        @{ Name = 'Amazon Polly'; Expected = 'AWSPolly' }
        @{ Name = 'Google Cloud'; Expected = 'GoogleCloud' }
        @{ Name = 'Murf AI'; Expected = 'MurfAI' }
        @{ Name = 'elevenlabs'; Expected = 'ElevenLabs' }
        @{ Name = 'SomethingNew'; Expected = 'SomethingNew' }
    ) {
        Resolve-TTSProviderName $Name | Should -Be $Expected
    }

    It 'returns null for empty input' {
        Resolve-TTSProviderName '' | Should -BeNullOrEmpty
    }
}

Describe 'Test-TTSSecretKey' {
    It 'treats <Key> as secret: <Secret>' -ForEach @(
        @{ Key = 'ApiKey'; Secret = $true }
        @{ Key = 'SecretKey'; Secret = $true }
        @{ Key = 'SecretAccessKey'; Secret = $true }
        @{ Key = 'Token'; Secret = $true }
        @{ Key = 'Region'; Secret = $false }
        @{ Key = 'AccessKey'; Secret = $false }
        @{ Key = 'Voice'; Secret = $false }
    ) {
        Test-TTSSecretKey $Key | Should -Be $Secret
    }
}

Describe 'Read-TTSSettings' {
    It 'returns defaults when the file does not exist' {
        $settings = Read-TTSSettings -Path (Join-Path $TestDrive 'missing.json')
        $settings.ConfigVersion | Should -Be '4.0'
        $settings.Output.Format | Should -Be 'mp3'
        $settings.Providers.Count | Should -Be 0
        $settings.NeedsSave | Should -BeFalse
    }

    It 'warns and uses defaults for an unreadable file' {
        $path = Join-Path $TestDrive 'broken.json'
        Set-Content -LiteralPath $path -Value '{ not json'
        $settings = Read-TTSSettings -Path $path
        $settings.Warnings.Count | Should -Be 1
        $settings.Providers.Count | Should -Be 0
    }

    It 'migrates the old GUI layout' {
        $path = Join-Path $TestDrive 'old-gui.json'
        @{
            Provider               = 'Microsoft Azure'
            OutputPath             = 'C:\Audio'
            ProviderConfigurations = @{
                'Microsoft Azure' = @{ ApiKey = 'abc123'; Region = 'uksouth'; Voice = 'en-GB-SoniaNeural' }
            }
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path
        $settings = Read-TTSSettings -Path $path
        $settings.SelectedProvider | Should -Be 'Azure'
        $settings.Output.Directory | Should -Be 'C:\Audio'
        $settings.Providers.Azure.Region | Should -Be 'uksouth'
        $settings.Providers.Azure.ApiKey | Should -Be 'abc123'
        $settings.NeedsSave | Should -BeTrue
    }

    It 'migrates the Default.json profile layout and clears placeholder keys' {
        $path = Join-Path $TestDrive 'profile.json'
        @{
            Profiles = @{
                Default = @{
                    SelectedProvider = 'Google Cloud'
                    Processing       = @{ OutputDirectory = 'D:\Out' }
                    Providers        = @{
                        'Google Cloud' = @{ ApiKey = 'demo-google-key'; DefaultVoice = 'en-GB-Wavenet-A' }
                        'AWS Polly'    = @{ AccessKey = 'AKIA'; SecretKey = 'your-secret-key'; Region = 'eu-west-2' }
                    }
                }
            }
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path
        $settings = Read-TTSSettings -Path $path
        $settings.SelectedProvider | Should -Be 'GoogleCloud'
        $settings.Output.Directory | Should -Be 'D:\Out'
        $settings.Providers.GoogleCloud.ApiKey | Should -Be ''
        $settings.Providers.GoogleCloud.Voice | Should -Be 'en-GB-Wavenet-A'
        $settings.Providers.AWSPolly.SecretKey | Should -Be ''
        $settings.Providers.AWSPolly.AccessKey | Should -Be 'AKIA'
    }

    It 'registers loaded secrets with the logger so they are masked' {
        Import-Module (Join-Path $script:RepoRoot 'Modules/Logging.psm1') -Force -Global
        $path = Join-Path $TestDrive 'mask.json'
        @{ Provider = 'OpenAI'; ProviderConfigurations = @{ OpenAI = @{ ApiKey = 'loaded-secret-98765' } } } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $path
        $null = Read-TTSSettings -Path $path
        Protect-LogText 'value loaded-secret-98765 here' | Should -Be 'value *** here'
    }

    It 'reads nested values in the current layout as hashtables' {
        $path = Join-Path $TestDrive 'current.json'
        @{
            ConfigVersion    = '4.0'
            SelectedProvider = 'OpenAI'
            Output           = @{ Directory = 'E:\Speech'; Format = 'wav'; ExistingFiles = 'Skip' }
            Providers        = @{ OpenAI = @{ Model = 'gpt-4o-mini-tts'; Voice = 'alloy' } }
            VoiceOptions     = @{ OpenAI = @{ Speed = 1.25 } }
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path
        $settings = Read-TTSSettings -Path $path
        $settings.NeedsSave | Should -BeFalse
        $settings.Output.Format | Should -Be 'wav'
        $settings.Output.ExistingFiles | Should -Be 'Skip'
        $settings.Providers.OpenAI | Should -BeOfType [hashtable]
        $settings.VoiceOptions.OpenAI.Speed | Should -Be 1.25
    }
}

Describe 'Save-TTSSettings' {
    It 'round-trips non-secret settings' {
        $path = Join-Path $TestDrive 'roundtrip.json'
        $settings = New-TTSSettings
        $settings.SelectedProvider = 'Azure'
        $settings.Providers.Azure = @{ Region = 'uksouth'; Voice = 'en-GB-RyanNeural' }
        Save-TTSSettings -Settings $settings -Path $path | Should -Be ([System.IO.Path]::GetFullPath($path))
        $loaded = Read-TTSSettings -Path $path
        $loaded.SelectedProvider | Should -Be 'Azure'
        $loaded.Providers.Azure.Voice | Should -Be 'en-GB-RyanNeural'
        Test-Path "$path.tmp" | Should -BeFalse
    }

    It 'never writes a secret in plain text' {
        $path = Join-Path $TestDrive 'secret.json'
        $settings = New-TTSSettings
        $settings.Providers.Azure = @{ ApiKey = 'super-secret-value'; Region = 'uksouth' }
        Save-TTSSettings -Settings $settings -Path $path | Out-Null
        Get-Content -LiteralPath $path -Raw | Should -Not -Match 'super-secret-value'
    }

    It 'drops secrets on systems without DPAPI' -Skip:$script:IsWindowsHost {
        $path = Join-Path $TestDrive 'nodpapi.json'
        $settings = New-TTSSettings
        $settings.Providers.Azure = @{ ApiKey = 'super-secret-value'; Region = 'uksouth' }
        Save-TTSSettings -Settings $settings -Path $path | Out-Null
        $loaded = Read-TTSSettings -Path $path
        $loaded.Providers.Azure.ContainsKey('ApiKey') | Should -BeFalse
        $loaded.Providers.Azure.Region | Should -Be 'uksouth'
    }

    It 'encrypts secrets with DPAPI and decrypts them on load' -Skip:(-not $script:IsWindowsHost) {
        $path = Join-Path $TestDrive 'dpapi.json'
        $settings = New-TTSSettings
        $settings.Providers.Azure = @{ ApiKey = 'super-secret-value'; Region = 'uksouth' }
        Save-TTSSettings -Settings $settings -Path $path | Out-Null
        (Get-Content -LiteralPath $path -Raw) | Should -Match '"ApiKey":\s*"dpapi:'
        $loaded = Read-TTSSettings -Path $path
        $loaded.Providers.Azure.ApiKey | Should -Be 'super-secret-value'
        $loaded.NeedsSave | Should -BeFalse
    }

    It 'warns when a secret cannot be decrypted' -Skip:(-not $script:IsWindowsHost) {
        $path = Join-Path $TestDrive 'bad-dpapi.json'
        @{
            ConfigVersion = '4.0'
            Providers     = @{ Azure = @{ ApiKey = 'dpapi:00ff'; Region = 'uksouth' } }
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path
        $loaded = Read-TTSSettings -Path $path
        $loaded.Providers.Azure.ApiKey | Should -Be ''
        $loaded.Warnings.Count | Should -Be 1
    }
}
