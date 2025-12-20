# Pester smoke test for MurfAITTSProvider

Describe 'MurfAITTSProvider class basic functionality' {
    BeforeAll {
        Import-Module -Force "$PSScriptRoot\..\..\..\Providers\Murf AI.psm1"
    }
    It 'Can instantiate MurfAITTSProvider' {
        $provider = [MurfAITTSProvider]::new(@{})
        $provider | Should -Not -BeNullOrEmpty
    }
    It 'GetConfigurationSchema returns hashtable with ApiKey.Required = $true' {
        $provider = [MurfAITTSProvider]::new(@{})
        $schema = $provider.GetConfigurationSchema()
        $schema | Should -BeOfType 'hashtable'
        $schema.ApiKey.Required | Should -Be $true
    }
    It 'ValidateConfiguration returns $true for 20-char key' {
        $provider = [MurfAITTSProvider]::new(@{})
        $result = $provider.ValidateConfiguration(@{ ApiKey = 'x' * 20 })
        $result | Should -Be $true
    }
}
