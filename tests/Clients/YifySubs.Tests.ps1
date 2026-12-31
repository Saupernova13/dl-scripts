BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Add-Type -AssemblyName System.IO.Compression
}

Describe 'Get-YifySubsCandidate' {
    BeforeEach {
        $script:Http = Use-DlFakeHttp
        $script:Page = New-DlFakeResponse -Text (Get-DlFixture -Area yifysubs -Name 'movie-page.html' -Raw)
        Mock -ModuleName DlScripts Wait-DlDelay { }
    }
    AfterEach { Reset-DlFakeHttp }

    It 'keeps only the wanted language and names the best-matching release' {
        $script:Http.AddRoute('.', $script:Page)
        $found = @(InModuleScope DlScripts { Get-YifySubsCandidate -ImdbId 'tt14308636' -VideoName 'Spirited.2022.1080p.WEBRip.x264-RARBG' })
        $found.Count | Should -Be 1
        $found[0].Url | Should -Be 'https://subtitles.yts-subs.com/subtitles/spirited-2022-english-yify-461113.zip'
        $found[0].Source | Should -Be 'yify'
        $found[0].Name | Should -Be 'Spirited.2022.1080p.WEBRip.x264-RARBG'
        @($script:Http.GetRequests()).Uri | Should -Be @('https://yts-subs.com/movie-imdb/tt14308636')
    }

    It 'pads a short IMDb id to seven digits' {
        $script:Http.AddRoute('.', (New-DlFakeResponse))
        @(InModuleScope DlScripts { Get-YifySubsCandidate -ImdbId '95705' -VideoName 'x' }).Count | Should -Be 0
        @($script:Http.GetRequests()).Uri | Should -Be @('https://yts-subs.com/movie-imdb/tt0095705')
    }

    It 'uses the base and download URLs it is given' {
        $script:Http.AddRoute('.', $script:Page)
        $found = @(InModuleScope DlScripts { Get-YifySubsCandidate -ImdbId '1' -VideoName 'Spirited' -BaseUrl 'https://mirror.test/' -DownloadUrl 'https://files.test/z/' })
        @($script:Http.GetRequests()).Uri | Should -Be @('https://mirror.test/movie-imdb/tt0000001')
        $found[0].Url | Should -Be 'https://files.test/z/spirited-2022-english-yify-461113.zip'
    }

    It 'gives no candidates when the site has no such film' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Status 404 -Text 'x'))
        @(InModuleScope DlScripts { Get-YifySubsCandidate -ImdbId '1' -VideoName 'x' }).Count | Should -Be 0
    }

    It 'lets other site failures through' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Fault))
        { InModuleScope DlScripts { Get-YifySubsCandidate -ImdbId '1' -VideoName 'x' } } | Should -Throw '*injected network failure*'
    }

    It 'gives none for a language it cannot name' {
        @(InModuleScope DlScripts { Get-YifySubsCandidate -ImdbId '1' -VideoName 'x' -Language 'zzz' }).Count | Should -Be 0
        @($script:Http.GetRequests()).Count | Should -Be 0
    }
}

Describe 'Get-YifySubsBytes' {
    BeforeEach {
        $script:Candidate = [pscustomobject]@{ Url = 'https://subtitles.yts-subs.com/subtitles/a.zip' }
        $script:Http = Use-DlFakeHttp
        function script:Set-Download {
            param([byte[]]$Bytes)
            $script:Http.AddRoute('^GET https://subtitles\.yts-subs\.com/subtitles/a\.zip\n', (New-DlFakeResponse -Bytes $Bytes))
        }
    }
    AfterEach { Reset-DlFakeHttp }

    It 'returns the bytes of the largest srt inside the zip' {
        $stream = New-Object System.IO.MemoryStream
        $zip = New-Object System.IO.Compression.ZipArchive $stream, ([System.IO.Compression.ZipArchiveMode]::Create), $true
        foreach ($entry in @(@('small.srt', 'Hi'), @('big/a.srt', 'Hello there, this one is longer'), @('readme.txt', 'a much much much longer text file that is not a subtitle'))) {
            $writer = New-Object System.IO.StreamWriter($zip.CreateEntry($entry[0]).Open())
            $writer.Write($entry[1])
            $writer.Dispose()
        }
        $zip.Dispose()
        Set-Download $stream.ToArray()
        $bytes = InModuleScope DlScripts -Parameters @{ Candidate = $script:Candidate } { Get-YifySubsBytes -Candidate $Candidate }
        [System.Text.Encoding]::UTF8.GetString($bytes) | Should -Be 'Hello there, this one is longer'
    }

    It 'throws when the answer is not a zip' {
        Set-Download ([System.Text.Encoding]::UTF8.GetBytes('<html>nope</html>'))
        { InModuleScope DlScripts -Parameters @{ Candidate = $script:Candidate } { Get-YifySubsBytes -Candidate $Candidate } } | Should -Throw '*no subtitle archive*'
    }

    It 'throws when the zip holds no srt' {
        $stream = New-Object System.IO.MemoryStream
        $zip = New-Object System.IO.Compression.ZipArchive $stream, ([System.IO.Compression.ZipArchiveMode]::Create), $true
        $writer = New-Object System.IO.StreamWriter($zip.CreateEntry('a.txt').Open())
        $writer.Write('x')
        $writer.Dispose()
        $zip.Dispose()
        Set-Download $stream.ToArray()
        { InModuleScope DlScripts -Parameters @{ Candidate = $script:Candidate } { Get-YifySubsBytes -Candidate $Candidate } } | Should -Throw '*no subtitle archive*'
    }
}
