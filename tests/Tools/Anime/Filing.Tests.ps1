BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Get-AnimeShowName' {
    It 'takes the show out of <Name>' -ForEach @(
        @{ Name = '[SubsPlease] Sousou no Frieren - 05 (1080p) [ABC].mkv'; Show = 'Sousou no Frieren' }
        @{ Name = '[Judas] Sousou no Frieren (Season 01) [1080p][Dual-Audio] (Batch)'; Show = 'Sousou no Frieren' }
        @{ Name = '[Tenrai-Sensei] Frieren_Beyond_Journeys_End Batch'; Show = 'Frieren Beyond Journeys End' }
        @{ Name = 'Frieren Beyond Journeys End S01 1080p CR WEBRip'; Show = 'Frieren Beyond Journeys End S01' }
    ) {
        InModuleScope DlScripts -Parameters @{ Name = $Name } { Get-AnimeShowName -TorrentName $Name } | Should -Be $Show
    }

    It 'gives nothing for an empty or unusable name' {
        InModuleScope DlScripts { Get-AnimeShowName -TorrentName '' } | Should -BeNullOrEmpty
        InModuleScope DlScripts { Get-AnimeShowName -TorrentName '[Group] (1080p)' } | Should -BeNullOrEmpty
    }
}

Describe 'Get-AnimeSavePath' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'files a series under <Root>\<Show>' {
        $path = InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Get-AnimeSavePath -Root $Root -TorrentName '[Judas] Sousou no Frieren (Season 01) [1080p] (Batch)' -Fallback 'Frieren' -Kind series }
        $path | Should -Be (Join-Path $script:Root 'Sousou no Frieren')
    }

    It 'reuses an existing show folder whatever its case and punctuation' {
        $existing = Join-Path $script:Root 'sousou-no frieren'
        New-Item -ItemType Directory -Path $existing | Out-Null
        $path = InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Get-AnimeSavePath -Root $Root -TorrentName '[SubsPlease] Sousou no Frieren - 05 (1080p)' -Fallback 'x' -Kind series }
        $path | Should -Be $existing
    }

    It 'falls back to the query when the release name has no show, then to the root' {
        InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Get-AnimeSavePath -Root $Root -TorrentName '[Group] (1080p)' -Fallback 'Dandadan' -Kind series } | Should -Be (Join-Path $script:Root 'Dandadan')
        InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Get-AnimeSavePath -Root $Root -TorrentName '' -Fallback '' -Kind series } | Should -Be $script:Root
    }

    It 'leaves a movie loose in the movie root' {
        InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Get-AnimeSavePath -Root $Root -TorrentName '[Group] Kimi no Na wa (2016) [1080p]' -Fallback 'Your Name' -Kind movie } | Should -Be $script:Root
    }

    It 'creates nothing' {
        InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Get-AnimeSavePath -Root $Root -TorrentName '[G] Show - 01' -Fallback 'Show' -Kind series } | Out-Null
        @(Get-ChildItem -LiteralPath $script:Root -Directory).Count | Should -Be 0
    }
}
