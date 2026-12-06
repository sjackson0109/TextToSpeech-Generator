# Contract tests that every provider module must pass, plus provider-specific request checks.
# HTTP is always mocked: these tests never call a real API.

BeforeDiscovery {
    $providerRoot = Join-Path $PSScriptRoot '..\..\providers'
    $script:ProviderCases = Get-ChildItem -Path $providerRoot -Filter '*.psm1' | ForEach-Object {
        @{ Name = $_.BaseName; Path = $_.FullName }
    }
}

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    Import-Module (Join-Path $script:RepoRoot 'Modules\TTSProviderBase.psm1') -Force

    function Get-XamlControlNames {
        param([string]$FileName)
        $path = Join-Path (Join-Path $script:RepoRoot 'XAML') $FileName
        if (-not (Test-Path $path)) { return $null }
        [xml]$xml = Get-Content -LiteralPath $path -Raw
        $ns = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
        $ns.AddNamespace('x', 'http://schemas.microsoft.com/winfx/2006/xaml')
        return @($xml.SelectNodes('//*[@x:Name]', $ns) | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') })
    }

    function New-FakeAudioResponse {
        param([byte[]]$Bytes = [byte[]](0x49, 0x44, 0x33, 1, 2, 3), [string]$ContentType = 'audio/mpeg')
        return @{ StatusCode = 200; ContentType = $ContentType; Bytes = $Bytes; Text = $null; Json = $null }
    }
}

Describe 'Provider <Name>' -ForEach $script:ProviderCases {
    BeforeAll {
        $module = Import-Module $Path -Force -PassThru
        $factory = Get-Command -Module $module.Name -Name "New-$($Name)TTSProviderInstance"
        $script:Provider = & $factory
    }

    It 'loads and exposes a factory that returns a TTSProvider' {
        $script:Provider | Should -Not -BeNullOrEmpty
        $script:Provider.GetType().BaseType.Name | Should -Be 'TTSProvider'
    }

    It 'uses its file name as the canonical provider name' {
        $script:Provider.Name | Should -Be $Name
        (& (Get-Command -Module $Name -Name Get-TTSProviderInfo)).Name | Should -Be $Name
    }

    It 'reports a display name, a text limit and formats' {
        $info = $script:Provider.GetProviderInfo()
        $info.DisplayName | Should -Not -BeNullOrEmpty
        $info.MaxTextLength | Should -BeGreaterThan 100
        $info.SupportedFormats | Should -Not -BeNullOrEmpty
    }

    It 'rejects an empty configuration' {
        $script:Provider.ValidateConfiguration(@{}).IsValid | Should -BeFalse
    }

    It 'binds every configuration field to a control in its dialog' {
        $names = Get-XamlControlNames -FileName $script:Provider.GetConfigDialogFile()
        $names | Should -Not -BeNullOrEmpty -Because "$($script:Provider.GetConfigDialogFile()) must exist"
        $names | Should -Contain 'SaveButton'
        foreach ($field in $script:Provider.GetConfigurationFields()) { $names | Should -Contain $field.Control }
    }

    It 'binds every advanced field to a control in its dialog' {
        $names = Get-XamlControlNames -FileName $script:Provider.GetAdvancedDialogFile()
        $names | Should -Not -BeNullOrEmpty
        foreach ($field in $script:Provider.GetAdvancedFields()) { $names | Should -Contain $field.Control }
    }

    It 'returns voice options without credentials and without network calls' {
        Mock -ModuleName $Name Invoke-TTSHttpRequest { throw 'no network in unit tests' }
        $options = $script:Provider.GetVoiceOptions()
        @($options.Voices).Count | Should -BeGreaterThan 0
    }

    It 'fails cleanly, without writing a file, when configuration is missing' {
        $out = Join-Path $TestDrive "$Name-missing.mp3"
        $result = $script:Provider.Synthesise('Hello', $out, @{})
        $result.Success | Should -BeFalse
        $result.Error | Should -Match 'required|Configuration'
        Test-Path $out | Should -BeFalse
    }

    It 'does not leave a file behind when the API fails' {
        Mock -ModuleName $Name Invoke-TTSHttpRequest { throw [System.Exception]::new('HTTP 401 Unauthorized') }
        $region = if ($Name -eq 'Azure') { 'uksouth' } else { 'eu-west-2' }
        $settings = @{ ApiKey = 'test-key'; AccessKey = 'AKIDEXAMPLE'; SecretKey = 'secret'; Region = $region }
        $out = Join-Path $TestDrive "$Name-fail.mp3"
        $result = $script:Provider.Synthesise('Hello', $out, $settings)
        $result.Success | Should -BeFalse
        $result.Error | Should -Match '401'
        Test-Path $out | Should -BeFalse
    }
}

Describe 'Azure requests' {
    BeforeAll { Import-Module (Join-Path $script:RepoRoot 'providers\Azure.psm1') -Force }

    It 'escapes user text and derives the locale from the voice' {
        $ssml = New-AzureSsml -Text 'Fish & <chips>' -Voice 'en-GB-SoniaNeural'
        $ssml | Should -Match "xml:lang='en-GB'"
        $ssml | Should -Match 'Fish &amp; &lt;chips&gt;'
        { [xml]$ssml } | Should -Not -Throw
    }

    It 'adds prosody and style only when set' {
        $plain = New-AzureSsml -Text 'Hi' -Voice 'en-US-JennyNeural'
        $plain | Should -Not -Match 'prosody'
        $styled = New-AzureSsml -Text 'Hi' -Voice 'en-US-JennyNeural' -Rate 1.25 -Pitch -2 -Style 'cheerful'
        $styled | Should -Match "rate='1.25'"
        $styled | Should -Match "pitch='-2st'"
        $styled | Should -Match "style='cheerful'"
    }

    It 'synthesises long text in chunks and writes one file' {
        Mock -ModuleName Azure Invoke-TTSHttpRequest { New-FakeAudioResponse -Bytes ([byte[]](1, 2)) }
        $provider = New-AzureTTSProviderInstance -Config @{ ApiKey = 'k'; Datacenter = 'uksouth' }
        $out = Join-Path $TestDrive 'azure-long.mp3'
        $text = (1..400 | ForEach-Object { "This is sentence $_." }) -join ' '
        $result = $provider.Synthesise($text, $out, @{})
        $result.Success | Should -BeTrue
        $result.Chunks | Should -BeGreaterThan 1
        (Get-Item $out).Length | Should -Be (2 * $result.Chunks)
        Should -Invoke -ModuleName Azure Invoke-TTSHttpRequest -ParameterFilter { $Uri -eq 'https://uksouth.tts.speech.microsoft.com/cognitiveservices/v1' -and $Headers['X-Microsoft-OutputFormat'] -eq 'audio-24khz-96kbitrate-mono-mp3' }
    }
}

Describe 'Google Cloud requests' {
    BeforeAll { Import-Module (Join-Path $script:RepoRoot 'providers\GoogleCloud.psm1') -Force }

    It 'sends the key in a header, not the URL, and decodes audioContent' {
        Mock -ModuleName GoogleCloud Invoke-TTSHttpRequest { @{ StatusCode = 200; ContentType = 'application/json'; Json = [PSCustomObject]@{ audioContent = 'AQID' } } }
        $bytes = Invoke-GoogleCloudSynthesis -Text 'Hi' -Settings @{ ApiKey = 'AIzaTEST'; Voice = 'en-GB-Neural2-A' }
        $bytes | Should -Be @(1, 2, 3)
        Should -Invoke -ModuleName GoogleCloud Invoke-TTSHttpRequest -ParameterFilter { $Uri -notmatch 'key=' -and $Headers['X-Goog-Api-Key'] -eq 'AIzaTEST' }
    }

    It 'derives the language from the voice and clamps audio settings' {
        $body = New-GoogleSynthesisRequest -Text 'Hi' -Settings @{ Voice = 'en-GB-Wavenet-B'; Rate = 9; Format = 'wav' } | ConvertFrom-Json
        $body.voice.languageCode | Should -Be 'en-GB'
        $body.audioConfig.speakingRate | Should -Be 4
        $body.audioConfig.audioEncoding | Should -Be 'LINEAR16'
    }
}

Describe 'OpenAI requests' {
    BeforeAll { Import-Module (Join-Path $script:RepoRoot 'providers\OpenAI.psm1') -Force }

    It 'builds a speech request with defaults' {
        $body = New-OpenAISpeechRequest -Text 'Hi' -Settings @{} | ConvertFrom-Json
        $body.model | Should -Be 'gpt-4o-mini-tts'
        $body.voice | Should -Be 'alloy'
        $body.response_format | Should -Be 'mp3'
        $body.PSObject.Properties.Name | Should -Not -Contain 'speed'
    }

    It 'sends style instructions only to models that support them' {
        (New-OpenAISpeechRequest -Text 'Hi' -Settings @{ Style = 'Calm' } | ConvertFrom-Json).instructions | Should -Not -BeNullOrEmpty
        (New-OpenAISpeechRequest -Text 'Hi' -Settings @{ Style = 'Calm'; Model = 'tts-1' } | ConvertFrom-Json).PSObject.Properties.Name | Should -Not -Contain 'instructions'
    }

    It 'accepts modern project keys (no key-format check)' {
        (New-OpenAITTSProviderInstance).ValidateConfiguration(@{ ApiKey = 'sk-proj-abc_DEF-123' }).IsValid | Should -BeTrue
    }
}

Describe 'ElevenLabs requests' {
    BeforeAll { Import-Module (Join-Path $script:RepoRoot 'providers\ElevenLabs.psm1') -Force }

    It 'resolves premade voice names to ids without an API key' {
        Resolve-ElevenLabsVoiceId -Voice 'Rachel' | Should -Be '21m00Tcm4TlvDq8ikWAM'
        Resolve-ElevenLabsVoiceId -Voice '21m00Tcm4TlvDq8ikWAM' | Should -Be '21m00Tcm4TlvDq8ikWAM'
    }

    It 'calls the text-to-speech endpoint for the voice id' {
        Mock -ModuleName ElevenLabs Invoke-TTSHttpRequest { New-FakeAudioResponse }
        Mock -ModuleName ElevenLabs Get-ElevenLabsVoiceMap { [ordered]@{ 'Rachel' = '21m00Tcm4TlvDq8ikWAM' } }
        [void](Invoke-ElevenLabsSynthesis -Text 'Hi' -Settings @{ ApiKey = 'k'; Voice = 'Rachel' })
        Should -Invoke -ModuleName ElevenLabs Invoke-TTSHttpRequest -ParameterFilter { $Uri -eq 'https://api.elevenlabs.io/v1/text-to-speech/21m00Tcm4TlvDq8ikWAM?output_format=mp3_44100_128' }
    }
}

Describe 'Murf AI requests' {
    BeforeAll { Import-Module (Join-Path $script:RepoRoot 'providers\MurfAI.psm1') -Force }

    It 'converts the rate multiplier to Murf''s integer offset' {
        $body = New-MurfSpeechRequest -Text 'Hi' -Settings @{ Voice = 'en-UK-hazel'; Rate = 1.5; Pitch = 3 } | ConvertFrom-Json
        $body.rate | Should -Be 25
        $body.pitch | Should -Be 3
        $body.format | Should -Be 'MP3'
        $body.locale | Should -Be 'en-UK'
    }

    It 'downloads the audio file URL returned by the API' {
        Mock -ModuleName MurfAI Invoke-TTSHttpRequest -ParameterFilter { $Method -eq 'POST' } { @{ StatusCode = 200; Json = [PSCustomObject]@{ audioFile = 'https://cdn.example/a.mp3' } } }
        Mock -ModuleName MurfAI Invoke-TTSHttpRequest -ParameterFilter { $Uri -eq 'https://cdn.example/a.mp3' } { New-FakeAudioResponse -Bytes ([byte[]](7, 7)) }
        $bytes = Invoke-MurfAISynthesis -Text 'Hi' -Settings @{ ApiKey = 'k' }
        $bytes | Should -Be @(7, 7)
    }
}

Describe 'Telnyx requests' {
    BeforeAll { Import-Module (Join-Path $script:RepoRoot 'providers\Telnyx.psm1') -Force }

    It 'combines a bare voice name with the model' {
        Resolve-TelnyxVoice -Settings @{ Voice = 'luna'; Model = 'NaturalHD' } | Should -Be 'Telnyx.NaturalHD.luna'
        Resolve-TelnyxVoice -Settings @{ Voice = 'Telnyx.Natural.abbie' } | Should -Be 'Telnyx.Natural.abbie'
    }

    It 'requests binary output' {
        (New-TelnyxSpeechRequest -Text 'Hi' -Settings @{} | ConvertFrom-Json).output_type | Should -Be 'binary_output'
    }
}

Describe 'Amazon Polly requests' {
    BeforeAll { Import-Module (Join-Path $script:RepoRoot 'providers\AWSPolly.psm1') -Force }

    BeforeAll {
        # The published example secret from the AWS Signature Version 4 test suite (not a real credential)
        $script:AwsExampleSecret = 'wJalrXUtnFEMI/K7MDENG' + '+bPxRfiCYEXAMPLEKEY'  # ggignore
    }

    It 'signs requests exactly as the AWS SigV4 test suite expects (get-vanilla)' {
        $headers = New-AwsSigV4Headers -Method GET -Uri 'https://example.amazonaws.com/' -Region 'us-east-1' -Service 'service' `
            -AccessKey 'AKIDEXAMPLE' -SecretKey $script:AwsExampleSecret -Timestamp ([datetime]::new(2015, 8, 30, 12, 36, 0, [DateTimeKind]::Utc))
        $headers['Authorization'] | Should -Be 'AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31'
        $headers['X-Amz-Date'] | Should -Be '20150830T123600Z'
    }

    It 'sorts query parameters when signing (get-vanilla-query-order-key)' {
        $headers = New-AwsSigV4Headers -Method GET -Uri 'https://example.amazonaws.com/?Param2=value2&Param1=value1' -Region 'us-east-1' -Service 'service' `
            -AccessKey 'AKIDEXAMPLE' -SecretKey $script:AwsExampleSecret -Timestamp ([datetime]::new(2015, 8, 30, 12, 36, 0, [DateTimeKind]::Utc))
        $headers['Authorization'] | Should -Match 'Signature=b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500$'
    }

    It 'wraps text in escaped SSML only when prosody is needed' {
        (New-PollySpeechRequest -Text 'A & B' -Settings @{} | ConvertFrom-Json).TextType | Should -Be 'text'
        $body = New-PollySpeechRequest -Text 'A & B' -Settings @{ Rate = 1.2 } | ConvertFrom-Json
        $body.TextType | Should -Be 'ssml'
        $body.Text | Should -Be '<speak><prosody rate="120%">A &amp; B</prosody></speak>'
    }

    It 'accepts the older AccessKeyId/SecretAccessKey names' {
        (New-AWSPollyTTSProviderInstance).ValidateConfiguration(@{ AccessKeyId = 'AKID'; SecretAccessKey = 's'; Region = 'eu-west-2' }).IsValid | Should -BeTrue
    }
}
