@{
    RootModule = 'MurfAI.psm1'
    ModuleVersion = '1.1.0.0'
    GUID = 'b1e2c7e2-1e2a-4b2a-9e2a-1e2a4b2a9e2a'
    Author = 'Simon Jackson / @sjackson0109'
    CompanyName = 'TextToSpeech-Generator'
    Copyright = '(c) 2025 Simon Jackson. All rights reserved.'
    Description = 'Murf AI TTS provider module for TextToSpeech-Generator. Provides class-based, modular TTS integration with robust error handling and dynamic voice retrieval. The module does not persist secrets; the caller supplies ApiKey via configuration.'
    FunctionsToExport = @('ShowConfigurationDialog','ProcessTTS')
    VariablesToExport = @('ProviderOptimisationSettings')
    CmdletsToExport = @()
    AliasesToExport = @()
    CompatiblePSEditions = @('Desktop','Core')
    PowerShellVersion = '5.1'
    RequiredModules = @('Logging')
    HelpInfoUri = 'https://github.com/sjackson0109/TextToSpeech-Generator/blob/main/docs/providers/Murf%20AI.md'
    ProjectUri = 'https://github.com/sjackson0109/TextToSpeech-Generator'
    PrivateData = @{}
}
