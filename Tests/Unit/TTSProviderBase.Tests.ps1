BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\Modules\TTSProviderBase.psm1') -Force
}

Describe 'Split-TTSText' {
    It 'returns short text unchanged' {
        @(Split-TTSText -Text 'Hello world.' -MaxLength 100) | Should -Be @('Hello world.')
    }

    It 'never exceeds the maximum length and keeps every word' {
        $text = (1..200 | ForEach-Object { "Sentence number $_ is here." }) -join ' '
        $chunks = @(Split-TTSText -Text $text -MaxLength 250)
        $chunks.Count | Should -BeGreaterThan 1
        $chunks | ForEach-Object { $_.Length | Should -BeLessOrEqual 250 }
        ($chunks -join ' ') | Should -Be $text
    }

    It 'prefers sentence boundaries' {
        $text = ('A' * 60) + '. ' + ('B' * 60) + '. ' + ('C' * 60) + '.'
        $chunks = @(Split-TTSText -Text $text -MaxLength 130)
        $chunks[0] | Should -Be (('A' * 60) + '. ' + ('B' * 60) + '.')
    }

    It 'hard-splits a single word longer than the limit' {
        $chunks = @(Split-TTSText -Text ('x' * 45) -MaxLength 20)
        $chunks | Should -Be @(('x' * 20), ('x' * 20), ('x' * 5))
    }
}

Describe 'ConvertTo-TTSXmlText' {
    It 'escapes XML special characters' {
        ConvertTo-TTSXmlText -Text "Fish & chips <b> 'quoted' ""double""" | Should -Be 'Fish &amp; chips &lt;b&gt; &apos;quoted&apos; &quot;double&quot;'
    }
}

Describe 'Join-TTSAudioChunks' {
    It 'concatenates MP3 chunks' {
        $joined = Join-TTSAudioChunks -Chunks @(([byte[]](1, 2)), ([byte[]](3, 4))) -Format 'mp3'
        $joined | Should -Be @(1, 2, 3, 4)
    }

    It 'merges WAV chunks into one valid RIFF file' {
        function New-Wav([byte[]]$pcm) {
            $ms = New-Object System.IO.MemoryStream
            $w = New-Object System.IO.BinaryWriter($ms)
            $w.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $w.Write([int](36 + $pcm.Length)); $w.Write([Text.Encoding]::ASCII.GetBytes('WAVE'))
            $w.Write([Text.Encoding]::ASCII.GetBytes('fmt ')); $w.Write([int]16); $w.Write([int16]1); $w.Write([int16]1); $w.Write([int]24000); $w.Write([int]48000); $w.Write([int16]2); $w.Write([int16]16)
            $w.Write([Text.Encoding]::ASCII.GetBytes('data')); $w.Write([int]$pcm.Length); $w.Write($pcm)
            $w.Flush(); return , $ms.ToArray()
        }
        $joined = Join-TTSAudioChunks -Chunks @((New-Wav ([byte[]](1, 2, 3, 4))), (New-Wav ([byte[]](5, 6)))) -Format 'wav'
        $offset = Find-WavDataOffset -Bytes $joined
        [BitConverter]::ToInt32($joined, $offset + 4) | Should -Be 6
        $joined[($offset + 8)..($offset + 13)] | Should -Be @(1, 2, 3, 4, 5, 6)
        [BitConverter]::ToInt32($joined, 4) | Should -Be ($joined.Length - 8)
    }
}

Describe 'Write-TTSAudioFile' {
    It 'creates missing folders and leaves no partial file' {
        $path = Join-Path $TestDrive 'out\nested\audio.mp3'
        Write-TTSAudioFile -Path $path -Bytes ([byte[]](1, 2, 3)) | Should -Be ([IO.Path]::GetFullPath($path))
        [IO.File]::ReadAllBytes($path) | Should -Be @(1, 2, 3)
        Test-Path "$path.partial" | Should -BeFalse
    }

    It 'refuses to write an empty file' {
        { Write-TTSAudioFile -Path (Join-Path $TestDrive 'empty.mp3') -Bytes ([byte[]]@()) } | Should -Throw
    }
}

Describe 'Invoke-TTSHttpRequest' {
    It 'returns the response bytes' {
        Mock -ModuleName TTSProviderBase Invoke-WebRequest {
            [PSCustomObject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = 'audio/mpeg' }; RawContentStream = [IO.MemoryStream]::new([byte[]](9, 8, 7)); Content = $null }
        }
        $result = Invoke-TTSHttpRequest -Provider 'Test' -Uri 'https://example.test/' -InitialDelayMs 0
        $result.Bytes | Should -Be @(9, 8, 7)
        $result.StatusCode | Should -Be 200
    }

    It 'parses JSON responses' {
        Mock -ModuleName TTSProviderBase Invoke-WebRequest {
            $bytes = [Text.Encoding]::UTF8.GetBytes('{"audioContent":"AQID"}')
            [PSCustomObject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = 'application/json; charset=utf-8' }; RawContentStream = [IO.MemoryStream]::new($bytes); Content = $null }
        }
        (Invoke-TTSHttpRequest -Provider 'Test' -Uri 'https://example.test/' -InitialDelayMs 0).Json.audioContent | Should -Be 'AQID'
    }

    It 'retries transient failures and then succeeds' {
        $script:calls = 0
        Mock -ModuleName TTSProviderBase Invoke-WebRequest {
            $script:calls++
            if ($script:calls -lt 3) { throw [System.Net.WebException]::new('timed out') }
            [PSCustomObject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = 'audio/mpeg' }; RawContentStream = [IO.MemoryStream]::new([byte[]](1)); Content = $null }
        }
        (Invoke-TTSHttpRequest -Provider 'Test' -Uri 'https://example.test/' -MaxRetries 3 -InitialDelayMs 0).Bytes | Should -Be @(1)
        Should -Invoke -ModuleName TTSProviderBase Invoke-WebRequest -Times 3 -Exactly
    }

    It 'throws a TTSProviderException without the API key in the message' {
        Mock -ModuleName TTSProviderBase Invoke-WebRequest { throw [System.Net.WebException]::new('boom') }
        $caught = $null
        try { Invoke-TTSHttpRequest -Provider 'Test' -Uri 'https://example.test/v1?key=SECRET123' -MaxRetries 1 -InitialDelayMs 0 } catch { $caught = $_.Exception }
        $caught | Should -Not -BeNullOrEmpty
        $caught.GetType().Name | Should -Be 'TTSProviderException'
        $caught.Message | Should -Not -Match 'SECRET123'
        $caught.Provider | Should -Be 'Test'
    }
}
