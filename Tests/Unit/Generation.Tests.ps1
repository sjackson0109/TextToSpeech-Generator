BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    Import-Module (Join-Path $script:RepoRoot 'Modules\Generation.psm1') -Force
    $script:FakeModulePath = Join-Path $script:RepoRoot 'Tests\Fixtures\FakeProvider.psm1'
    Import-Module $script:FakeModulePath -Force
    $script:Provider = New-FakeProviderTTSProviderInstance -Config @{ ApiKey = 'test' }
}

Describe 'ConvertTo-SafeFileName' {
    It 'replaces characters Windows does not allow' {
        ConvertTo-SafeFileName -Name 'a<b>c:d"e/f\g|h?i*j' | Should -Be 'a_b_c_d_e_f_g_h_i_j'
    }
    It 'trims trailing dots and spaces' {
        ConvertTo-SafeFileName -Name 'welcome. . ' | Should -Be 'welcome'
    }
    It 'avoids reserved device names' {
        ConvertTo-SafeFileName -Name 'CON' | Should -Be '_CON'
    }
    It 'falls back when nothing usable remains' {
        ConvertTo-SafeFileName -Name '???' -Fallback 'row_3' | Should -Be 'row_3'
    }
}

Describe 'Import-TTSScript' {
    It 'reads the documented SCRIPT,FILENAME format' {
        $rows = @(Import-TTSScript -Path (Join-Path $script:RepoRoot 'examples\sample.csv'))
        $rows.Count | Should -BeGreaterThan 3
        $rows[0].Row | Should -Be 2
        $rows[0].FileName | Should -Be 'welcome_greeting'
        $rows[0].Text | Should -Match '^Welcome to TechCorp'
        @($rows | Where-Object Error).Count | Should -Be 0
    }

    It 'accepts lower-case and alternative column names' {
        $path = Join-Path $TestDrive 'alt.csv'
        "text,name`n""Hello, world"",greeting" | Set-Content -Path $path -Encoding UTF8
        $row = Import-TTSScript -Path $path
        $row.Text | Should -Be 'Hello, world'
        $row.FileName | Should -Be 'greeting'
    }

    It 'flags rows with missing text or file name' {
        $path = Join-Path $TestDrive 'gaps.csv'
        "SCRIPT,FILENAME`n,empty_text`nHello,`nFine,ok" | Set-Content -Path $path -Encoding UTF8
        $rows = @(Import-TTSScript -Path $path)
        $rows[0].Error | Should -Be 'SCRIPT is empty'
        $rows[1].Error | Should -Be 'FILENAME is empty'
        $rows[2].Error | Should -BeNullOrEmpty
    }

    It 'explains a missing column' {
        $path = Join-Path $TestDrive 'bad.csv'
        "Words,Out`nHello,x" | Set-Content -Path $path -Encoding UTF8
        { Import-TTSScript -Path $path } | Should -Throw '*SCRIPT column*'
    }

    It 'keeps non-ASCII text intact' {
        $path = Join-Path $TestDrive 'utf8.csv'
        "SCRIPT,FILENAME`n""Café crème – £5"",menu" | Set-Content -Path $path -Encoding UTF8
        (Import-TTSScript -Path $path).Text | Should -Be 'Café crème – £5'
    }
}

Describe 'New-TTSJobList' {
    It 'creates one unique, safe output path per row' {
        $rows = @(
            [PSCustomObject]@{ Row = 2; Text = 'a'; FileName = 'greeting' }
            [PSCustomObject]@{ Row = 3; Text = 'b'; FileName = 'Greeting' }
            [PSCustomObject]@{ Row = 4; Text = 'c'; FileName = 'menu.mp3' }
            [PSCustomObject]@{ Row = 5; Text = 'd'; FileName = 'a/b' }
        )
        $jobs = New-TTSJobList -Rows $rows -OutputDirectory $TestDrive -Extension 'mp3'
        $jobs.FileName | Should -Be @('greeting.mp3', 'Greeting_2.mp3', 'menu.mp3', 'a_b.mp3')
        $jobs[0].OutputPath | Should -Be (Join-Path $TestDrive 'greeting.mp3')
    }
}

Describe 'Invoke-TTSBatch' {
    It 'generates every file and reports a summary' {
        $out = Join-Path $TestDrive 'batch1'
        $rows = 1..3 | ForEach-Object { [PSCustomObject]@{ Row = $_; Text = "Line $_"; FileName = "line$_" } }
        $jobs = New-TTSJobList -Rows $rows -OutputDirectory $out
        $state = New-TTSGenerationState
        $summary = Invoke-TTSBatch -Provider $script:Provider -Jobs $jobs -State $state 6>$null
        $summary.Succeeded | Should -Be 3
        $summary.Failed | Should -Be 0
        $state.Completed | Should -Be 3
        $state.Done | Should -BeTrue
        Get-Content (Join-Path $out 'line2.mp3') -Raw | Should -Be 'Line 2'
    }

    It 'continues after a failed row and lists the failure' {
        $rows = @(
            [PSCustomObject]@{ Row = 2; Text = 'ok one'; FileName = 'one' }
            [PSCustomObject]@{ Row = 3; Text = 'please FAIL'; FileName = 'two' }
            [PSCustomObject]@{ Row = 4; Text = ''; FileName = 'three'; Error = 'SCRIPT is empty' }
            [PSCustomObject]@{ Row = 5; Text = 'ok four'; FileName = 'four' }
        )
        $jobs = New-TTSJobList -Rows $rows -OutputDirectory (Join-Path $TestDrive 'batch2')
        $summary = Invoke-TTSBatch -Provider $script:Provider -Jobs $jobs 6>$null
        $summary.Succeeded | Should -Be 2
        $summary.Failed | Should -Be 2
        $summary.Failures.Row | Should -Be @(3, 4)
        Test-Path (Join-Path $TestDrive 'batch2\two.mp3') | Should -BeFalse
    }

    It 'stops at the first authentication failure' {
        $rows = 1..4 | ForEach-Object { [PSCustomObject]@{ Row = $_; Text = 'AUTHFAIL'; FileName = "f$_" } }
        $summary = Invoke-TTSBatch -Provider $script:Provider -Jobs (New-TTSJobList -Rows $rows -OutputDirectory $TestDrive) 6>$null
        $summary.Failed | Should -Be 1
        $summary.Cancelled | Should -BeTrue
    }

    It 'skips existing files when asked' {
        $out = Join-Path $TestDrive 'batch3'
        New-Item -ItemType Directory -Path $out | Out-Null
        Set-Content -Path (Join-Path $out 'keep.mp3') -Value 'original'
        $jobs = New-TTSJobList -Rows @([PSCustomObject]@{ Row = 2; Text = 'new'; FileName = 'keep' }) -OutputDirectory $out
        $summary = Invoke-TTSBatch -Provider $script:Provider -Jobs $jobs -ExistingFiles Skip 6>$null
        $summary.Skipped | Should -Be 1
        (Get-Content (Join-Path $out 'keep.mp3') -Raw).Trim() | Should -Be 'original'
    }

    It 'stops when cancelled' {
        $state = New-TTSGenerationState
        $state.Cancel = $true
        $jobs = New-TTSJobList -Rows @([PSCustomObject]@{ Row = 2; Text = 'x'; FileName = 'x' }) -OutputDirectory $TestDrive
        $summary = Invoke-TTSBatch -Provider $script:Provider -Jobs $jobs -State $state 6>$null
        $summary.Cancelled | Should -BeTrue
        $summary.Succeeded | Should -Be 0
    }
}

Describe 'Start-TTSGenerationJob' {
    It 'runs a batch in the background and reports progress through its state' {
        $out = Join-Path $TestDrive 'background'
        $rows = 1..3 | ForEach-Object { [PSCustomObject]@{ Row = $_; Text = "Background $_"; FileName = "bg$_" } }
        $jobs = New-TTSJobList -Rows $rows -OutputDirectory $out
        $job = Start-TTSGenerationJob -ProviderName 'FakeProvider' -ProviderModulePath $script:FakeModulePath -Settings @{ ApiKey = 'k' } -Jobs $jobs
        $summary = Complete-TTSGenerationJob -Job $job -TimeoutSeconds 60
        $summary.Succeeded | Should -Be 3
        Get-Content (Join-Path $out 'bg3.mp3') -Raw | Should -Be 'Background 3'
        $messages = Receive-TTSStateMessages -State $job.State
        ($messages.Message -join "`n") | Should -Match 'Created bg1.mp3'
        @(Receive-TTSStateMessages -State $job.State).Count | Should -Be 0
    }

    It 'can be cancelled while running' {
        $rows = 1..20 | ForEach-Object { [PSCustomObject]@{ Row = $_; Text = "Slow $_"; FileName = "slow$_" } }
        $jobs = New-TTSJobList -Rows $rows -OutputDirectory (Join-Path $TestDrive 'cancel')
        $job = Start-TTSGenerationJob -ProviderName 'FakeProvider' -ProviderModulePath $script:FakeModulePath -Settings @{ ApiKey = 'k'; DelayMs = 100 } -Jobs $jobs
        Start-Sleep -Milliseconds 400
        Stop-TTSGenerationJob -Job $job
        $summary = Complete-TTSGenerationJob -Job $job -TimeoutSeconds 60
        $summary.Cancelled | Should -BeTrue
        $summary.Succeeded | Should -BeLessThan 20
    }

    It 'reports a provider that cannot be loaded instead of hanging' {
        $jobs = New-TTSJobList -Rows @([PSCustomObject]@{ Row = 2; Text = 'x'; FileName = 'x' }) -OutputDirectory $TestDrive
        $job = Start-TTSGenerationJob -ProviderName 'Missing' -ProviderModulePath (Join-Path $TestDrive 'nope.psm1') -Jobs $jobs
        $summary = Complete-TTSGenerationJob -Job $job -TimeoutSeconds 60
        $summary.Failed | Should -Be 1
        (Receive-TTSStateMessages -State $job.State).Message -join ' ' | Should -Match 'failed to start'
    }
}
