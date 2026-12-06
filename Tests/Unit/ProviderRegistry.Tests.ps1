BeforeAll {
    $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    Import-Module (Join-Path $repoRoot 'Modules\Logging.psm1') -Force
    New-LoggingSystem -LogPath (Join-Path $TestDrive 'registry.log') -Level 'ERROR' 6>$null
    Import-Module (Join-Path $repoRoot 'Modules\Providers.psm1') -Force 6>$null
    $script:ProviderFiles = @(Get-ChildItem -Path (Join-Path $repoRoot 'providers') -Filter '*.psm1' | ForEach-Object BaseName)
}

Describe 'Provider registry' {
    It 'loads every provider in the providers folder' {
        $names = @(Get-AvailableTTSProviders)
        $names.Count | Should -Be $script:ProviderFiles.Count
        foreach ($file in $script:ProviderFiles) { $names | Should -Contain $file }
    }

    It 'lists providers with display names and Loaded status' {
        $rows = @(Get-AvailableProviders)
        $rows | ForEach-Object { $_.Status | Should -Be 'Loaded' }
        ($rows | Where-Object Name -eq 'AWSPolly').DisplayName | Should -Be 'Amazon Polly'
        ($rows | Where-Object Name -eq 'Azure').DisplayName | Should -Be 'Microsoft Azure'
    }

    It 'returns the same provider instance each time, case-insensitively' {
        $first = Get-TTSProvider -ProviderName 'Azure'
        $first.GetType().BaseType.Name | Should -Be 'TTSProvider'
        [object]::ReferenceEquals($first, (Get-TTSProvider -ProviderName 'azure')) | Should -BeTrue
    }

    It 'returns $null for an unknown provider' {
        Get-TTSProvider -ProviderName 'Twilio' 6>$null | Should -BeNullOrEmpty
    }

    It 'reports unconfigured providers as Not Configured' {
        $capabilities = Test-TTSProviderCapabilities
        $capabilities['OpenAI'].Status | Should -Be 'Not Configured'
    }
}
