BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-Row {
        param([hashtable]$Over = @{})
        $row = @{
            IDSubtitleFile = '1'; SubFormat = 'srt'; SubSumCD = '1'; SubForeignPartsOnly = '0'
            SubAutoTranslation = '0'; SubBad = '0'; SubLastTS = '01:21:50'; MovieReleaseName = 'Film.1988.1080p.BluRay.x264'
            SubFileName = 'film.srt'; SubDownloadsCnt = '100'; MatchedBy = 'imdbid'; SubHearingImpaired = '0'
            MovieFPS = '23.976'; SubDownloadLink = 'https://example.invalid/1.gz'; IDMovieImdb = '95705'
            MovieKind = 'movie'; MovieName = 'Film'; MovieYear = '1988'
        }
        foreach ($key in $Over.Keys) { $row[$key] = $Over[$key] }
        [pscustomobject]$row
    }
    function script:New-HttpError {
        param([int]$Status)
        $failure = New-Object System.Net.Http.HttpRequestException 'GET x returned an error'
        $failure.Data['StatusCode'] = $Status
        $failure
    }
}

Describe 'Get-OpenSubtitlesHash' {
    It 'matches the reference OpenSubtitles hash' {
        $root = New-DlTestRoot
        try {
            $path = Join-Path $root 'file.bin'
            [System.IO.File]::WriteAllBytes($path, [byte[]](0..199999 | ForEach-Object { $_ % 251 }))
            $hash = InModuleScope DlScripts -Parameters @{ Path = $path } { Get-OpenSubtitlesHash -Path $Path }
            $hash.Size | Should -Be 200000
            $hash.Hash | Should -Be 'e19d5212c9812cd6'
        } finally { Remove-DlTestRoot -Root $root }
    }
}

Describe 'Get-OpenSubtitlesTitleYear' {
    It 'reads <name>' -ForEach @(
        @{ name = 'The Naked Gun From The Files Of Police Squad! (1988) [1080p] [BluRay] [YTS.MX]'; title = 'The Naked Gun From The Files Of Police Squad!'; year = 1988 }
        @{ name = 'Koi Mil Gaya 2003 Hindi 720p DvDRip'; title = 'Koi Mil Gaya'; year = 2003 }
        @{ name = 'Love,.Rosie.2014.1080p.BluRay.x264.YIFY'; title = 'Love, Rosie'; year = 2014 }
        @{ name = '2001 A Space Odyssey (1968)'; title = '2001 A Space Odyssey'; year = 1968 }
        @{ name = 'Danganronpa The Stage'; title = 'Danganronpa The Stage'; year = 0 }
        @{ name = 'Red.Riding.The.Year.Of.Our.Lord.1983.2009.1080p.BluRay.x264.AAC5.1-[YTS.MX]'; title = 'Red Riding The Year Of Our Lord 1983'; year = 2009 }
        @{ name = 'Blade Runner 2049 (2017) [2160p]'; title = 'Blade Runner 2049'; year = 2017 }
    ) {
        $result = InModuleScope DlScripts -Parameters @{ Name = $name } { Get-OpenSubtitlesTitleYear -Name $Name }
        $result.Title | Should -Be $title
        $result.Year | Should -Be $year
    }
}

Describe 'Search-OpenSubtitles' {
    BeforeEach {
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Calls = @()
        $script:Answer = Get-DlFixture -Area opensubtitles -Name 'search-imdb.json' -Raw | ConvertFrom-Json
        Mock -ModuleName DlScripts Invoke-DlHttp { $script:Calls += , @{ Uri = $Uri; Headers = $Headers; As = $As }; $script:Answer }
    }

    It 'orders the segments alphabetically, lowercases them and sends the open-API user agent' {
        InModuleScope DlScripts { Search-OpenSubtitles -Segment @{ sublanguageid = 'eng'; query = 'The Naked Gun'; imdbid = '95705' } | Out-Null }
        $script:Calls[0].Uri | Should -Be 'https://rest.opensubtitles.org/search/imdbid-95705/query-the%20naked%20gun/sublanguageid-eng'
        $script:Calls[0].Headers['User-Agent'] | Should -Be 'TemporaryUserAgent'
        $script:Calls[0].As | Should -Be 'Json'
    }

    It 'uses the base URL it is given' {
        InModuleScope DlScripts { Search-OpenSubtitles -Segment @{ imdbid = '1' } -BaseUrl 'https://mirror.test/' | Out-Null }
        $script:Calls[0].Uri | Should -Be 'https://mirror.test/search/imdbid-1'
    }

    It 'returns every row with all fields as strings' {
        $rows = @(InModuleScope DlScripts { Search-OpenSubtitles -Segment @{ imdbid = '95705' } })
        $rows.Count | Should -Be 2
        $rows[0].IDSubtitleFile | Should -Be '1951001'
        $rows[0].SubDownloadsCnt | Should -Be '4200'
        $rows[0].MovieYear | Should -Be '1988'
    }

    It 'treats the one empty object of an empty answer as no rows' {
        $script:Answer = Get-DlFixture -Area opensubtitles -Name 'search-empty.json' -Raw | ConvertFrom-Json
        @(InModuleScope DlScripts { Search-OpenSubtitles -Segment @{ imdbid = '1' } }).Count | Should -Be 0
    }

    It 'fills a field the API leaves out with an empty string' {
        $script:Answer = [pscustomobject]@{ IDSubtitleFile = '9' }
        $rows = @(InModuleScope DlScripts { Search-OpenSubtitles -Segment @{ imdbid = '1' } })
        $rows[0].SubFormat | Should -Be ''
    }
}

Describe 'Find-OpenSubtitlesImdbId' {
    It 'rejects a film of the right year with another title' {
        Mock -ModuleName DlScripts Search-OpenSubtitles { New-Row @{ MovieName = 'Stuart Little'; MovieYear = '1999'; IDMovieImdb = '164912' } }
        InModuleScope DlScripts { Find-OpenSubtitlesImdbId -Title '3 Little Pigs' -Year 1999 } | Should -BeNullOrEmpty
    }

    It 'returns the id of the exact title' {
        Mock -ModuleName DlScripts Search-OpenSubtitles {
            New-Row @{ MovieName = 'Stuart Little'; MovieYear = '1999'; IDMovieImdb = '164912' }
            New-Row @{ MovieName = 'Three Kings'; MovieYear = '1999'; IDMovieImdb = '120188' }
        }
        InModuleScope DlScripts { Find-OpenSubtitlesImdbId -Title 'Three Kings' -Year 1999 } | Should -Be '120188'
    }
}

Describe 'Get-OpenSubtitlesCandidate' {
    It 'drops what cannot be the whole film and puts the hash match first' {
        $rows = @(
            New-Row @{ IDSubtitleFile = 'cd2'; SubSumCD = '2' }
            New-Row @{ IDSubtitleFile = 'forced'; SubForeignPartsOnly = '1' }
            New-Row @{ IDSubtitleFile = 'short'; SubLastTS = '00:37:04' }
            New-Row @{ IDSubtitleFile = 'long'; SubLastTS = '02:10:00' }
            New-Row @{ IDSubtitleFile = 'sub'; SubFormat = 'sub' }
            New-Row @{ IDSubtitleFile = 'popular'; SubDownloadsCnt = '90000' }
            New-Row @{ IDSubtitleFile = 'hash'; MatchedBy = 'moviehash'; SubDownloadsCnt = '10' }
            New-Row @{ IDSubtitleFile = 'hash' }
        )
        $found = @(InModuleScope DlScripts -Parameters @{ Rows = $rows } {
                Get-OpenSubtitlesCandidate -Result $Rows -VideoName 'Film.1988.1080p.BluRay.x264-[YTS.MX]' -Duration 5100 -Fps 23.976
            })
        $found.Id | Should -Be @('hash', 'popular')
        $found[0].Source | Should -Be 'opensubtitles'
    }

    It 'prefers a release-name match over raw popularity' {
        $rows = @(
            New-Row @{ IDSubtitleFile = 'dvd'; MovieReleaseName = 'Film.1988.DVDRip.XviD'; SubDownloadsCnt = '50000' }
            New-Row @{ IDSubtitleFile = 'yts'; MovieReleaseName = 'Film.1988.1080p.BluRay.x264.AAC-[YTS.MX]'; SubDownloadsCnt = '500' }
        )
        $found = @(InModuleScope DlScripts -Parameters @{ Rows = $rows } {
                Get-OpenSubtitlesCandidate -Result $Rows -VideoName 'Film.1988.1080p.BluRay.x264.AAC-[YTS.MX]' -Duration 5100 -Fps 0
            })
        $found[0].Id | Should -Be 'yts'
    }
}

Describe 'Find-OpenSubtitles' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $folder = Join-Path $script:Root 'Film (1988) [1080p]'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $script:Video = Join-Path $folder 'Film.1988.mkv'
        [System.IO.File]::WriteAllBytes($script:Video, [byte[]](1..200))
        $script:Segments = @()
        Mock -ModuleName DlScripts Search-OpenSubtitles {
            $script:Segments += , $Segment
            if ($Segment.ContainsKey('moviehash')) { return }
            New-Row @{ IDSubtitleFile = 'a'; MatchedBy = 'imdbid' }
        }
        Mock -ModuleName DlScripts Find-OpenSubtitlesImdbId { '95705' }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'hashes the file, finds the IMDb id from the folder name, then searches by it' {
        $found = InModuleScope DlScripts -Parameters @{ Path = $script:Video } { Find-OpenSubtitles -Path $Path -Duration 5100 }
        $found.ImdbId | Should -Be '95705'
        $found.Year | Should -Be 1988
        @($found.Candidates).Count | Should -Be 1
        $script:Segments[0].ContainsKey('moviehash') | Should -BeTrue
        $script:Segments[1].imdbid | Should -Be '95705'
        Should -Invoke -ModuleName DlScripts Find-OpenSubtitlesImdbId -Times 1 -Exactly -ParameterFilter { $Title -eq 'Film' -and $Year -eq 1988 }
    }

    It 'takes the IMDb id it is given without a title search' {
        InModuleScope DlScripts -Parameters @{ Path = $script:Video } { Find-OpenSubtitles -Path $Path -ImdbId 'tt0095705' } | Out-Null
        $script:Segments[1].imdbid | Should -Be '95705'
        Should -Invoke -ModuleName DlScripts Find-OpenSubtitlesImdbId -Times 0 -Exactly
    }
}

Describe 'Get-OpenSubtitlesBytes' {
    BeforeEach {
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Candidate = [pscustomobject]@{ Url = 'https://example.invalid/1.gz' }
    }

    It 'unzips the gzipped subtitle' {
        $stream = New-Object System.IO.MemoryStream
        $gzip = New-Object System.IO.Compression.GZipStream $stream, ([System.IO.Compression.CompressionMode]::Compress)
        $text = [System.Text.Encoding]::UTF8.GetBytes('Hello subtitle')
        $gzip.Write($text, 0, $text.Length)
        $gzip.Dispose()
        $script:Packed = $stream.ToArray()
        Mock -ModuleName DlScripts Invoke-DlHttp { , $script:Packed }
        $bytes = InModuleScope DlScripts -Parameters @{ Candidate = $script:Candidate } { Get-OpenSubtitlesBytes -Candidate $Candidate }
        [System.Text.Encoding]::UTF8.GetString($bytes) | Should -Be 'Hello subtitle'
    }

    It 'reports an HTTP error answer as a refusal, so the run can stop asking' {
        Mock -ModuleName DlScripts Invoke-DlHttp { throw (New-HttpError -Status 404) }
        { InModuleScope DlScripts -Parameters @{ Candidate = $script:Candidate } { Get-OpenSubtitlesBytes -Candidate $Candidate } } |
            Should -Throw '*refused the download: HTTP 404*'
    }

    It 'reports a plain-text answer as a refusal' {
        Mock -ModuleName DlScripts Invoke-DlHttp { , [System.Text.Encoding]::UTF8.GetBytes('Daily download limit reached') }
        { InModuleScope DlScripts -Parameters @{ Candidate = $script:Candidate } { Get-OpenSubtitlesBytes -Candidate $Candidate } } |
            Should -Throw '*refused the download: Daily download limit reached*'
    }

    It 'passes a network failure through unchanged' {
        Mock -ModuleName DlScripts Invoke-DlHttp { throw (New-Object System.Net.Http.HttpRequestException 'timed out') }
        { InModuleScope DlScripts -Parameters @{ Candidate = $script:Candidate } { Get-OpenSubtitlesBytes -Candidate $Candidate } } |
            Should -Throw 'timed out'
    }
}
