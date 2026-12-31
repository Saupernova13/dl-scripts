BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'ConvertFrom-YtsJson' {
    BeforeAll {
        $script:Movies = @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area yts -Name 'search-batman.json' -Raw) } { ConvertFrom-YtsJson -Json $Json })
    }

    It 'parses every movie with its torrents, in the API order' {
        $script:Movies.Count | Should -Be 4
        $script:Movies[0].Title | Should -Be 'Batman: Knightfall, Part 1'
        $script:Movies[0].Year | Should -Be 2026
        $script:Movies[0].Torrents.Count | Should -Be 4
        $script:Movies[2].Title | Should -Be 'Heart of Batman'
    }

    It 'reads quality, type, size, seeds, peers, hash and url' {
        $torrent = $script:Movies[1].Torrents[1]
        $torrent.Quality | Should -Be '1080p'
        $torrent.Type | Should -Be 'bluray'
        $torrent.Size | Should -Be '1.65 GB'
        $torrent.SizeBytes | Should -BeOfType [long]
        $torrent.Seeds | Should -Be 26
        $torrent.Seeds | Should -BeOfType [int]
        $torrent.SizeBytes | Should -Be 1771674010
        $torrent.Peers | Should -Be 6
        $torrent.Hash | Should -Be 'EEFB928EBA924F306AE958FEC3413AE32900573E'
        $torrent.Url | Should -Be 'https://yts.pw/torrent/download/EEFB928EBA924F306AE958FEC3413AE32900573E'
    }

    It 'builds the magnet with the hash, the encoded name and the eight trackers' {
        $torrent = $script:Movies[1].Torrents[1]
        $torrent.Magnet | Should -BeLike 'magnet:?xt=urn:btih:EEFB928EBA924F306AE958FEC3413AE32900573E&dn=Batman+Azteca*(2025)+%5B1080p+BluRay%5D+%5BYTS%5D&tr=*'
        ([regex]::Matches($torrent.Magnet, '&tr=')).Count | Should -Be 8
        $torrent.Magnet | Should -BeLike '*&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce*'
    }

    It 'reads the IMDb id and plot, and leaves them empty when the API omits them' {
        $script:Movies[0].Imdb | Should -Be 'tt32333324'
        $script:Movies[0].Plot | Should -BeLike 'When the mysterious behemoth k*'
        $json = '{"status":"ok","data":{"movie_count":1,"movies":[{"title":"B","year":2001,"rating":1,"torrents":[{"quality":"720p","type":"web","size":"1 GB","size_bytes":1,"seeds":2,"peers":1,"hash":"AB","url":"u"}]}]}}'
        $movie = @(InModuleScope DlScripts -Parameters @{ Json = $json } { ConvertFrom-YtsJson -Json $Json })[0]
        $movie.Imdb | Should -Be ''
        $movie.Plot | Should -Be ''
    }

    It 'treats an answer without movies as nothing' {
        @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area yts -Name 'search-empty.json' -Raw) } { ConvertFrom-YtsJson -Json $Json }).Count | Should -Be 0
    }

    It 'leaves out a movie without torrents' {
        $json = '{"status":"ok","data":{"movie_count":2,"movies":[{"title":"A","year":2000,"rating":1,"torrents":[]},{"title":"B","year":2001,"rating":1,"torrents":[{"quality":"720p","type":"web","size":"1 GB","size_bytes":1,"seeds":2,"peers":1,"hash":"AB","url":"u"}]}]}}'
        $movies = @(InModuleScope DlScripts -Parameters @{ Json = $json } { ConvertFrom-YtsJson -Json $Json })
        $movies.Count | Should -Be 1
        $movies[0].Title | Should -Be 'B'
    }

    It 'throws the API message when the status is not ok' {
        { InModuleScope DlScripts { ConvertFrom-YtsJson -Json '{"status":"error","status_message":"boom"}' } } | Should -Throw '*boom*'
    }
}

Describe 'Search-Yts' {
    BeforeEach { $script:Http = Use-DlFakeHttp }
    AfterEach { Reset-DlFakeHttp }

    It 'asks the given base URL for the query encoded, sorted by seeds, limited to 50' {
        # The route matches the URI as sent; the recorded one is shown unescaped.
        $sent = [regex]::Escape('GET https://yts.example/api/v2/list_movies.json?query_term=Batman+%26+co&sort_by=seeds&limit=50') + '\n'
        $script:Http.AddRoute($sent, (New-DlFakeResponse -Text (Get-DlFixture -Area yts -Name 'search-batman.json' -Raw)))
        $movies = @(InModuleScope DlScripts { Search-Yts -Query 'Batman & co' -BaseUrl 'https://yts.example/' })
        @($script:Http.GetRequests()).Count | Should -Be 1
        $movies.Count | Should -Be 4
    }

    It 'defaults to yts.bz' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Text (Get-DlFixture -Area yts -Name 'search-empty.json' -Raw)))
        @(InModuleScope DlScripts { Search-Yts -Query 'x' }).Count | Should -Be 0
        $script:Http.GetRequests()[0].Uri | Should -BeLike 'https://yts.bz/api/v2/list_movies.json?*'
    }
}
