# Live tests: real HTTP to kisskh.co. Run with Invoke-Tests.ps1 -Live. They catch the site changing
# underneath us: a bumped appVer (stale kkey constants), a renamed route, a changed response shape.
# See docs/sources/kisskh.md.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest -RealNetwork
}

Describe 'KissKH (live)' -Tag 'Live' {
    It 'search finds Bad Buddy (id 4540)' {
        $rows = @(InModuleScope DlScripts { Search-KissKH -Query 'Bad Buddy' })
        @($rows | Where-Object { $_.id -eq 4540 }).Count | Should -Be 1
    }

    It 'search with no hits returns an empty list' {
        @(InModuleScope DlScripts { Search-KissKH -Query 'zzzqqqxxxnotashow' }).Count | Should -Be 0
    }

    It 'drama 4540 has 12 integer episodes' {
        $drama = InModuleScope DlScripts { Get-KissKHDrama -Id 4540 }
        $drama.title | Should -Be 'Bad Buddy'
        @((InModuleScope DlScripts -Parameters @{ Drama = $drama } { (Select-TvEpisode -Drama $Drama).Episodes })).Count | Should -Be 12
    }

    It 'the stream endpoint accepts our kkey for episode 84998' {
        $url = InModuleScope DlScripts { Get-KissKHStreamUrl -EpisodeId 84998 }
        $url | Should -Not -BeNullOrEmpty
        $url | Should -Match '^https?://'
    }

    It 'the subtitle endpoint returns an English track for episode 84998' {
        $tracks = @(InModuleScope DlScripts { Get-KissKHSubtitleTrack -EpisodeId 84998 })
        $tracks.Count | Should -BeGreaterThan 0
        @($tracks | Where-Object { $_.land -eq 'en' }).Count | Should -BeGreaterThan 0
    }

    It 'the English subtitle decrypts to readable SRT' {
        $srt = InModuleScope DlScripts {
            $track = @(Get-KissKHSubtitleTrack -EpisodeId 84998) | Where-Object { $_.land -eq 'en' } | Select-Object -First 1
            Get-KissKHSubtitle -Track $track
        }
        $srt | Should -Match '\d\d:\d\d:\d\d,\d{3} --> \d\d:\d\d:\d\d,\d{3}'
        $srt | Should -Not -Match '^[A-Za-z0-9+/=\s]{200,}$'
    }
}
