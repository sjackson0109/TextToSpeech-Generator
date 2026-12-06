BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\Modules\Logging.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\Modules\Configuration.psm1') -Force
    New-LoggingSystem -LogPath (Join-Path $TestDrive 'config-tests.log') -Level 'ERROR' 6>$null
}

Describe 'Test-ConfigurationValid' {
    It 'accepts a well-formed Azure configuration' {
        $result = Test-ConfigurationValid -Provider 'Azure Cognitive Services' -Configuration @{ APIKey = 'a' * 32; Region = 'uksouth' } 6>$null
        $result.IsValid | Should -BeTrue
        $result.Errors | Should -BeNullOrEmpty
    }

    It 'rejects an Azure configuration without a key' {
        $result = Test-ConfigurationValid -Provider 'Azure Cognitive Services' -Configuration @{ Region = 'uksouth' } 6>$null
        $result.IsValid | Should -BeFalse
        $result.Errors | Should -Contain 'Azure API Key is required'
    }

    It 'rejects placeholder keys' {
        $result = Test-ConfigurationValid -Provider 'Google Cloud' -Configuration @{ APIKey = 'your-api-key-here' } 6>$null
        $result.IsValid | Should -BeFalse
    }

    It 'warns, but does not fail, for an unknown Azure region' {
        $result = Test-ConfigurationValid -Provider 'Azure Cognitive Services' -Configuration @{ APIKey = 'a' * 32; Region = 'moon-1' } 6>$null
        $result.IsValid | Should -BeTrue
        $result.Warnings | Should -Not -BeNullOrEmpty
    }

    It 'requires both AWS keys' {
        $result = Test-ConfigurationValid -Provider 'AWS Polly' -Configuration @{ AccessKey = 'AKIAEXAMPLE' } 6>$null
        $result.IsValid | Should -BeFalse
        $result.Errors | Should -Contain 'AWS Secret Key is required'
    }
}

Describe 'New-AdvancedConfigurationManager' {
    It 'loads top-level settings from a JSON file' {
        $path = Join-Path $TestDrive 'config.json'
        @{ ConfigVersion = '3.2'; Profiles = @{ Default = @{} } } | ConvertTo-Json -Depth 5 | Set-Content -Path $path
        $manager = New-AdvancedConfigurationManager -ConfigPath $path 6>$null
        $manager.CurrentConfiguration.ConfigVersion | Should -Be '3.2'
    }

    It 'falls back to the Development profile for an unknown profile name' {
        $manager = New-AdvancedConfigurationManager -ConfigPath (Join-Path $TestDrive 'missing.json') 6>$null
        $manager.SetCurrentProfile('NoSuchProfile') 6>$null
        $manager.CurrentProfile | Should -Be 'Development'
    }

    It 'survives a corrupt configuration file' {
        $path = Join-Path $TestDrive 'corrupt.json'
        Set-Content -Path $path -Value '{ not json'
        { New-AdvancedConfigurationManager -ConfigPath $path 6>$null } | Should -Not -Throw
    }
}
