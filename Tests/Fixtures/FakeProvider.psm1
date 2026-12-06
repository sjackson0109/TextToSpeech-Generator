using module ..\..\Modules\TTSProviderBase.psm1
# Test double: "synthesises" text into its UTF-8 bytes. Text containing FAIL triggers an error.

class FakeTTSProvider : TTSProvider {
    FakeTTSProvider() { $this.Init(@{}) }
    FakeTTSProvider([hashtable]$config) { $this.Init($config) }
    hidden [void] Init([hashtable]$config) {
        $this.Name = 'FakeProvider'
        $this.DisplayName = 'Fake'
        $this.MaxTextLength = 50
        if ($config) { $this.Configuration = $config } else { $this.Configuration = @{} }
    }
    [byte[]] SynthesiseChunk([string]$text, [hashtable]$settings) {
        if ($text -match 'AUTHFAIL') { throw [TTSProviderException]::new('FakeProvider', 'HTTP 401 Unauthorized', 401, '', $false) }
        if ($text -match 'FAIL') { throw 'simulated provider failure' }
        if ($settings['DelayMs']) { Start-Sleep -Milliseconds ([int]$settings['DelayMs']) }
        return [System.Text.Encoding]::UTF8.GetBytes($text)
    }
}

function New-FakeProviderTTSProviderInstance {
    param([hashtable]$Config = @{})
    return [FakeTTSProvider]::new($Config)
}

Export-ModuleMember -Function 'New-FakeProviderTTSProviderInstance'
