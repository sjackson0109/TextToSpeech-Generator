BeforeAll {
    $script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $script:RepoRoot 'Modules/GUI.psm1') -Force
}

Describe 'MainWindow.xaml' {
    It 'is well-formed XML and names every control the window code uses' {
        [xml]$xaml = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'XAML/MainWindow.xaml') -Raw
        $names = @($xaml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') })
        $source = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Modules/GUI.psm1') -Raw
        $block = [regex]::Match($source, "\`$names = @\('HeaderTitle'[^)]*\)").Value
        $required = @([regex]::Matches($block, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
        $required.Count | Should -BeGreaterThan 20
        foreach ($name in $required) { $names | Should -Contain $name }
    }
}

Describe 'ConvertTo-TTSOptionKey' {
    It 'maps <List> to <Key>' -ForEach @(
        @{ List = 'Voices'; Key = 'Voice' }
        @{ List = 'Models'; Key = 'Model' }
        @{ List = 'Engines'; Key = 'Engine' }
        @{ List = 'Styles'; Key = 'Style' }
        @{ List = 'Qualities'; Key = 'Quality' }
    ) {
        ConvertTo-TTSOptionKey $List | Should -Be $Key
    }
}

Describe 'Get-TTSVoiceOptionLists' {
    BeforeAll {
        $script:Options = @{
            Voices           = @('alloy', 'echo', 'nova')
            Models           = @('tts-1', 'gpt-4o-mini-tts')
            Formats          = @('mp3', 'wav')
            Defaults         = @{ Voices = 'echo'; Models = 'gpt-4o-mini-tts' }
            SupportsAdvanced = $true
        }
    }

    It 'lists voices first and leaves formats out' {
        $lists = Get-TTSVoiceOptionLists -VoiceOptions $script:Options
        $lists.Count | Should -Be 2
        $lists[0].Key | Should -Be 'Voice'
        $lists[1].Key | Should -Be 'Model'
    }

    It 'selects provider defaults' {
        $lists = Get-TTSVoiceOptionLists -VoiceOptions $script:Options
        $lists[0].Selected | Should -Be 'echo'
        $lists[1].Selected | Should -Be 'gpt-4o-mini-tts'
    }

    It 'prefers saved choices, including voices not in the list' {
        $lists = Get-TTSVoiceOptionLists -VoiceOptions $script:Options -Current @{ Voice = 'custom-voice'; Model = 'tts-1' }
        $lists[0].Selected | Should -Be 'custom-voice'
        $lists[1].Selected | Should -Be 'tts-1'
    }

    It 'works for every real provider' {
        Import-Module (Join-Path $script:RepoRoot 'Modules/Providers.psm1') -Force
        $null = Initialize-TTSProviders
        foreach ($name in (Get-AvailableTTSProviders)) {
            $provider = Get-TTSProvider -ProviderName $name
            $lists = Get-TTSVoiceOptionLists -VoiceOptions $provider.GetVoiceOptions()
            $lists[0].Key | Should -Be 'Voice' -Because "$name must offer voices"
            $lists[0].Items.Count | Should -BeGreaterThan 0 -Because "$name must list default voices"
            $choice = Get-TTSFormatChoice -VoiceOptions $provider.GetVoiceOptions() -SupportedFormats $provider.SupportedFormats
            if (@($provider.SupportedFormats).Count -gt 1) {
                $choice.PassToProvider | Should -BeTrue -Because "$name offers several formats, so the File Type choice must reach it"
            }
        }
    }
}

Describe 'Get-TTSFormatChoice' {
    It 'uses the provider format list and passes the choice on' {
        $choice = Get-TTSFormatChoice -VoiceOptions @{ Formats = @('mp3', 'wav', 'ogg'); Defaults = @{ Formats = 'mp3' } } -Preferred 'wav'
        $choice.Formats | Should -Be @('mp3', 'wav', 'ogg')
        $choice.Selected | Should -Be 'wav'
        $choice.PassToProvider | Should -BeTrue
    }

    It 'falls back to supported formats without overriding the provider' {
        $choice = Get-TTSFormatChoice -VoiceOptions @{ Voices = @('a') } -SupportedFormats @('mp3') -Preferred 'wav'
        $choice.Formats | Should -Be @('mp3')
        $choice.Selected | Should -Be 'mp3'
        $choice.PassToProvider | Should -BeFalse
    }
}

Describe 'ConvertTo-TTSFileExtension' {
    It 'maps <Format> to <Extension>' -ForEach @(
        @{ Format = 'mp3'; Extension = 'mp3' }
        @{ Format = 'mp3_44100_128'; Extension = 'mp3' }
        @{ Format = 'WAV'; Extension = 'wav' }
        @{ Format = 'pcm_16000'; Extension = 'wav' }
    ) {
        ConvertTo-TTSFileExtension $Format | Should -Be $Extension
    }
}

Describe 'New-TTSGenerationRequest' {
    It 'requires an output location' {
        $request = New-TTSGenerationRequest -Text 'Hello' -Output ''
        $request.Errors.Count | Should -Be 1
        $request.Jobs.Count | Should -Be 0
    }

    It 'requires text in single mode' {
        $request = New-TTSGenerationRequest -Text '  ' -Output $TestDrive
        $request.Errors[0] | Should -Match 'text'
    }

    It 'uses a full file path and swaps its extension for the format' {
        $target = Join-Path $TestDrive 'greeting.mp3'
        $request = New-TTSGenerationRequest -Text 'Hello' -Output $target -Format 'wav'
        $request.Errors.Count | Should -Be 0
        $request.Jobs.Count | Should -Be 1
        $request.Jobs[0].OutputPath | Should -Be (Join-Path $TestDrive 'greeting.wav')
    }

    It 'names the file when given a folder' {
        $request = New-TTSGenerationRequest -Text 'Hello' -Output $TestDrive -Format 'mp3'
        $request.Jobs[0].FileName | Should -Match '^speech_\d{8}_\d{6}\.mp3$'
        $request.OutputDirectory | Should -Be $TestDrive
    }

    It 'builds one job per CSV row in bulk mode' {
        $csv = Join-Path $TestDrive 'script.csv'
        "SCRIPT,FILENAME`nHello there,hello`nGoodbye,bye`n,empty" | Set-Content -LiteralPath $csv -Encoding UTF8
        $request = New-TTSGenerationRequest -BulkMode -InputFile $csv -Output (Join-Path $TestDrive 'out') -Format 'mp3_44100_128'
        $request.Errors.Count | Should -Be 0
        $request.Jobs.Count | Should -Be 3
        $request.Jobs[0].FileName | Should -Be 'hello.mp3'
        $request.Jobs[2].Error | Should -Not -BeNullOrEmpty
    }

    It 'rejects a file as bulk output' {
        $request = New-TTSGenerationRequest -BulkMode -InputFile 'x.csv' -Output 'C:\out\file.mp3'
        $request.Errors[0] | Should -Match 'folder'
    }

    It 'reports a missing CSV' {
        $request = New-TTSGenerationRequest -BulkMode -InputFile (Join-Path $TestDrive 'nope.csv') -Output $TestDrive
        $request.Errors[0] | Should -Match 'not found'
    }
}
