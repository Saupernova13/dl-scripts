BeforeAll {
    . (Join-Path $PSScriptRoot '..\Srt.ps1')
    . (Join-Path $PSScriptRoot '..\OpenSubtitles.ps1')
    $script:DlSubsMinGap = [TimeSpan]::Zero

    function New-Result {
        param([hashtable]$Over)
        $r = @{
            IDSubtitleFile = '1'; SubFormat = 'srt'; SubSumCD = '1'; SubForeignPartsOnly = '0'
            SubAutoTranslation = '0'; SubBad = '0'; SubLastTS = '01:21:50'; MovieReleaseName = 'Film.1988.1080p.BluRay.x264'
            SubFileName = 'film.srt'; SubDownloadsCnt = '100'; MatchedBy = 'imdbid'; SubHearingImpaired = '0'
            MovieFPS = '23.976'; SubDownloadLink = 'https://example.invalid/1.gz'; IDMovieImdb = '95705'
        }
        foreach ($k in $Over.Keys) { $r[$k] = $Over[$k] }
        [pscustomobject]$r
    }
}

Describe 'Get-DlMovieHash' {
    It 'matches the reference OpenSubtitles hash' {
        $path = Join-Path ([IO.Path]::GetTempPath()) "dlsubs-hash-$PID.bin"
        try {
            [IO.File]::WriteAllBytes($path, [byte[]](0..199999 | ForEach-Object { $_ % 251 }))
            $h = Get-DlMovieHash $path
            $h.Size | Should -Be 200000
            $h.Hash | Should -Be 'e19d5212c9812cd6'
        } finally { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue }
    }
}

Describe 'the remembered download limit' {
    BeforeEach { $script:DlSubsLimitFile = Join-Path $TestDrive 'sub\limit.txt' }

    It 'is in effect right after a refusal' {
        Set-DlSubsDownloadLimit
        Test-DlSubsDownloadLimit | Should -BeTrue
    }
    It 'has lapsed after 25 hours' {
        Set-DlSubsDownloadLimit
        [IO.File]::WriteAllText($script:DlSubsLimitFile, [datetime]::UtcNow.AddHours(-25).ToString('o'))
        Test-DlSubsDownloadLimit | Should -BeFalse
    }
    It 'ignores a garbled file' {
        Set-DlSubsDownloadLimit
        [IO.File]::WriteAllText($script:DlSubsLimitFile, 'not a time')
        Test-DlSubsDownloadLimit | Should -BeFalse
    }
    It 'is not in effect without a file' {
        Test-DlSubsDownloadLimit | Should -BeFalse
    }
}

Describe 'Get-DlTitleYear' {
    It 'reads <name>' -ForEach @(
        @{ name = 'The Naked Gun From The Files Of Police Squad! (1988) [1080p] [BluRay] [YTS.MX]'; title = 'The Naked Gun From The Files Of Police Squad!'; year = 1988 }
        @{ name = 'Koi Mil Gaya 2003 Hindi 720p DvDRip'; title = 'Koi Mil Gaya'; year = 2003 }
        @{ name = 'Love,.Rosie.2014.1080p.BluRay.x264.YIFY'; title = 'Love, Rosie'; year = 2014 }
        @{ name = '2001 A Space Odyssey (1968)'; title = '2001 A Space Odyssey'; year = 1968 }
        @{ name = 'Danganronpa The Stage'; title = 'Danganronpa The Stage'; year = 0 }
        @{ name = 'Red.Riding.The.Year.Of.Our.Lord.1983.2009.1080p.BluRay.x264.AAC5.1-[YTS.MX]'; title = 'Red Riding The Year Of Our Lord 1983'; year = 2009 }
        @{ name = 'Blade Runner 2049 (2017) [2160p]'; title = 'Blade Runner 2049'; year = 2017 }
    ) {
        $r = Get-DlTitleYear $name
        $r.Title | Should -Be $title
        $r.Year | Should -Be $year
    }
}

Describe 'Find-DlImdbId' {
    It 'rejects a film of the right year with another title' {
        Mock Invoke-DlSubsSearch { New-Result @{ MovieKind = 'movie'; MovieName = 'Stuart Little'; MovieYear = '1999'; IDMovieImdb = '164912' } }
        Find-DlImdbId -Title '3 Little Pigs' -Year 1999 | Should -BeNullOrEmpty
    }

    It 'returns the id of the exact title' {
        Mock Invoke-DlSubsSearch {
            New-Result @{ MovieKind = 'movie'; MovieName = 'Stuart Little'; MovieYear = '1999'; IDMovieImdb = '164912' }
            New-Result @{ MovieKind = 'movie'; MovieName = 'Three Kings'; MovieYear = '1999'; IDMovieImdb = '120188' }
        }
        Find-DlImdbId -Title 'Three Kings' -Year 1999 | Should -Be '120188'
    }
}

Describe 'Invoke-DlSubsSearch' {
    It 'orders the segments alphabetically and lower-cases them' {
        Mock Invoke-RestMethod { @() }
        Invoke-DlSubsSearch @{ sublanguageid = 'eng'; query = 'The Naked Gun'; imdbid = '95705' } | Out-Null
        Should -Invoke Invoke-RestMethod -ParameterFilter {
            $Uri -eq 'https://rest.opensubtitles.org/search/imdbid-95705/query-the%20naked%20gun/sublanguageid-eng'
        }
    }
}

Describe 'Get-DlSubtitleText' {
    BeforeAll {
        if (-not ('DlSubsTest.Http404' -as [type])) {
            Add-Type 'namespace DlSubsTest { public class Http404 : System.Net.WebResponse { public int StatusCode { get { return 404; } } } }'
        }
    }

    It 'reports an HTTP error answer as a refusal, so the batch stops' {
        Mock Invoke-WebRequest { throw (New-Object Net.WebException('404', $null, 'ProtocolError', (New-Object DlSubsTest.Http404))) }
        { Get-DlSubtitleText ([pscustomobject]@{ Url = 'https://example.invalid/1.gz' }) } |
            Should -Throw '*refused the download: HTTP 404*'
    }

    It 'passes a network failure through unchanged' {
        Mock Invoke-WebRequest { throw (New-Object Net.WebException('timed out')) }
        { Get-DlSubtitleText ([pscustomobject]@{ Url = 'https://example.invalid/1.gz' }) } | Should -Throw 'timed out'
    }
}

Describe 'Get-DlSubtitleCandidates' {
    It 'drops what cannot be the whole film and puts the hash match first' {
        $results = @(
            New-Result @{ IDSubtitleFile = 'cd2'; SubSumCD = '2' }
            New-Result @{ IDSubtitleFile = 'forced'; SubForeignPartsOnly = '1' }
            New-Result @{ IDSubtitleFile = 'short'; SubLastTS = '00:37:04' }
            New-Result @{ IDSubtitleFile = 'long'; SubLastTS = '02:10:00' }
            New-Result @{ IDSubtitleFile = 'sub'; SubFormat = 'sub' }
            New-Result @{ IDSubtitleFile = 'popular'; SubDownloadsCnt = '90000' }
            New-Result @{ IDSubtitleFile = 'hash'; MatchedBy = 'moviehash'; SubDownloadsCnt = '10' }
            New-Result @{ IDSubtitleFile = 'hash' }
        )
        $c = @(Get-DlSubtitleCandidates -Results $results -VideoName 'Film.1988.1080p.BluRay.x264-[YTS.MX]' -Duration 5100 -Fps 23.976)
        $c.Id | Should -Be @('hash', 'popular')
    }

    It 'prefers a release-name match over raw popularity' {
        $results = @(
            New-Result @{ IDSubtitleFile = 'dvd'; MovieReleaseName = 'Film.1988.DVDRip.XviD'; SubDownloadsCnt = '50000' }
            New-Result @{ IDSubtitleFile = 'yts'; MovieReleaseName = 'Film.1988.1080p.BluRay.x264.AAC-[YTS.MX]'; SubDownloadsCnt = '500' }
        )
        $c = @(Get-DlSubtitleCandidates -Results $results -VideoName 'Film.1988.1080p.BluRay.x264.AAC-[YTS.MX]' -Duration 5100 -Fps 0)
        $c[0].Id | Should -Be 'yts'
    }
}

Describe 'OpenSubtitles live' -Tag 'Live' {
    It 'finds English subtitles for a well-known film by IMDb id' {
        $r = @(Invoke-DlSubsSearch @{ imdbid = '95705'; sublanguageid = 'eng' })
        $r.Count | Should -BeGreaterThan 3
        $r[0].IDMovieImdb | Should -Be '95705'
    }
}
