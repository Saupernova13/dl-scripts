BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $script:Movies = @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area yts -Name 'search-batman.json' -Raw) } { ConvertFrom-YtsJson -Json $Json })
    function script:Get-Candidates {
        param([string]$Query = 'Batman', [string]$Quality = '1080p', [int]$Max = 15)
        InModuleScope DlScripts -Parameters @{ Movies = $script:Movies; Query = $Query; Quality = $Quality; Max = $Max } {
            Get-MovieCandidate -Movie $Movies -Query $Query -Quality $Quality -Max $Max
        }
    }
}

Describe 'ConvertTo-MovieQuality' {
    It 'maps the spellings to the labels YTS uses' -ForEach @(
        @{ In = '4k'; Out = '2160p' }, @{ In = 'UHD'; Out = '2160p' }, @{ In = '2160p'; Out = '2160p' }
        @{ In = '720'; Out = '720p' }, @{ In = ' 1080P '; Out = '1080p' }, @{ In = '3d'; Out = '3D' }
    ) {
        InModuleScope DlScripts -Parameters @{ In = $In } { ConvertTo-MovieQuality -Quality $In } | Should -Be $Out
    }
}

Describe 'Select-MovieTorrent' {
    It 'takes the BluRay of the quality even when a web torrent has more seeds' {
        $choice = InModuleScope DlScripts -Parameters @{ Movie = $script:Movies[1] } { Select-MovieTorrent -Torrent $Movie.Torrents -Quality '720p' }
        $choice.Torrent.Hash | Should -Be $script:Movies[1].Torrents[0].Hash
        $choice.Torrent.Type | Should -Be 'bluray'
        $choice.FellBack | Should -BeFalse
    }

    It 'takes the most seeded torrent of the quality when there is no BluRay' {
        $choice = InModuleScope DlScripts -Parameters @{ Movie = $script:Movies[3] } { Select-MovieTorrent -Torrent $Movie.Torrents -Quality '1080p' }
        $choice.Torrent.Seeds | Should -Be 19
        $choice.FellBack | Should -BeFalse
    }

    It 'falls back to the most seeded torrent of any quality when the quality is missing' {
        $choice = InModuleScope DlScripts -Parameters @{ Movie = $script:Movies[3] } { Select-MovieTorrent -Torrent $Movie.Torrents -Quality '2160p' }
        $choice.Torrent.Quality | Should -Be '1080p'
        $choice.Torrent.Seeds | Should -Be 19
        $choice.FellBack | Should -BeTrue
    }
}

Describe 'Get-MovieTitleMatch' {
    It 'scores an exact title 2, a containing title 1 and anything else 0, ignoring case and punctuation' {
        InModuleScope DlScripts { Get-MovieTitleMatch -Title 'Heart of Batman' -Query 'heart of batman!' } | Should -Be 2
        InModuleScope DlScripts { Get-MovieTitleMatch -Title 'Heart of Batman' -Query 'batman' } | Should -Be 1
        InModuleScope DlScripts { Get-MovieTitleMatch -Title 'Heart of Batman' -Query 'bat' } | Should -Be 0
    }
}

Describe 'Get-MovieTitleMatch with a year' {
    It 'drops the movie''s own trailing year from the query' -ForEach @(
        @{ Title = 'Ant-Man'; Query = 'Ant-Man 2015'; Year = 2015; Score = 2 }
        @{ Title = '1984'; Query = '1984'; Year = 1984; Score = 2 }
        @{ Title = 'Blade Runner 2049'; Query = 'Blade Runner 2049'; Year = 2017; Score = 2 }
        @{ Title = 'Batman'; Query = 'Batman 1989'; Year = 2022; Score = 0 }
        @{ Title = 'Doomsday Avengers'; Query = 'Avengers Doomsday 2026'; Year = 2026; Score = 0 }
    ) {
        InModuleScope DlScripts -Parameters @{ Title = $Title; Query = $Query; Year = $Year } { Get-MovieTitleMatch -Title $Title -Query $Query -Year $Year } | Should -Be $Score
    }
}

Describe 'Get-MovieCandidate' {
    It 'gives one candidate per movie, most seeded first when the titles match equally' {
        $candidates = @(Get-Candidates)
        $candidates.Count | Should -Be 4
        $candidates.Title | Should -Be @('Batman: Knightfall, Part 1 (2026)', 'Batman Azteca: Choque de Imperios (2025)', 'Lego DC Comics Super Heroes: Batman Be-Leaguered (2014)', 'Heart of Batman (2018)')
        $candidates[1].Label | Should -Be '1080p BluRay'
        $candidates[2].Label | Should -Be '1080p web'
    }

    It 'puts the exact title first whatever the seeds' {
        (Get-Candidates -Query 'Heart of Batman')[0].Title | Should -Be 'Heart of Batman (2018)'
    }

    It 'uses the preferred quality where a movie has it and falls back where it does not' {
        $candidates = @(Get-Candidates -Quality '2160p')
        $candidates[0].Label | Should -Be '2160p BluRay'
        $candidates[0].FellBack | Should -BeFalse
        $candidates[1].Label | Should -Be '1080p BluRay'
        $candidates[1].FellBack | Should -BeTrue
    }

    It 'puts a listing with the asked quality before a better-seeded duplicate that lacks it' {
        # YTS sometimes lists one film twice: a 720p-only entry next to the real multi-quality one.
        $torrent = { param($quality, $seeds) [pscustomobject]@{ Quality = $quality; Type = 'bluray'; Size = '1 GB'; SizeBytes = 1GB; Seeds = $seeds; Peers = 0; Hash = "h$quality$seeds"; Url = ''; Magnet = "magnet:?xt=urn:btih:h$quality$seeds" } }
        $duplicates = @(
            [pscustomobject]@{ Title = 'Heat'; Year = 1995; Imdb = ''; Plot = ''; Torrents = @(& $torrent '720p' 50) },
            [pscustomobject]@{ Title = 'Heat'; Year = 1995; Imdb = ''; Plot = ''; Torrents = @((& $torrent '720p' 3), (& $torrent '1080p' 5)) }
        )
        $candidates = @(InModuleScope DlScripts -Parameters @{ Movies = $duplicates } { Get-MovieCandidate -Movie $Movies -Query 'Heat' -Quality '1080p' -Max 5 })
        $candidates[0].Label | Should -Be '1080p BluRay'
        $candidates[0].FellBack | Should -BeFalse
        $candidates[1].FellBack | Should -BeTrue
    }

    It 'ranks an exact title with a year in the query before a better-seeded other film' {
        $torrent = { param($seeds) [pscustomobject]@{ Quality = '1080p'; Type = 'bluray'; Size = '1 GB'; SizeBytes = 1GB; Seeds = $seeds; Peers = 0; Hash = "h$seeds"; Url = ''; Magnet = "magnet:?xt=urn:btih:h$seeds" } }
        $films = @(
            [pscustomobject]@{ Title = 'Ant-Man and the Wasp'; Year = 2018; Imdb = ''; Plot = ''; Torrents = @(& $torrent 500) },
            [pscustomobject]@{ Title = 'Ant-Man'; Year = 2015; Imdb = 'tt0478970'; Plot = 'A thief.'; Torrents = @(& $torrent 5) }
        )
        $candidates = @(InModuleScope DlScripts -Parameters @{ Movies = $films } { Get-MovieCandidate -Movie $Movies -Query 'Ant-Man 2015' -Quality '1080p' -Max 5 })
        $candidates[0].Title | Should -Be 'Ant-Man (2015)'
        $candidates[0].Match | Should -Be 2
        $candidates[0].Imdb | Should -Be 'tt0478970'
        $candidates[0].Plot | Should -Be 'A thief.'
    }

    It 'keeps only the first -Max' {
        @(Get-Candidates -Max 2).Count | Should -Be 2
    }
}
