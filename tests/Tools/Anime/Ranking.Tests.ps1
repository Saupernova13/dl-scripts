BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-Row {
        param([string]$Title, [int]$Seeders = 10)
        [pscustomobject]@{ Title = $Title; Magnet = "magnet:?xt=urn:btih:$Seeders"; Size = '1 GiB'; Seeders = $Seeders }
    }
    function script:Get-Candidates {
        param([object[]]$Row, [string[]]$Preferred = @('judas', 'cerebrus'), [int]$Max = 75)
        InModuleScope DlScripts -Parameters @{ Row = $Row; Preferred = $Preferred; Max = $Max } { Get-AnimeCandidate -Row $Row -Preferred $Preferred -Max $Max }
    }
}

Describe 'Get-AnimeReleaseKind' {
    It 'reads <Title> as <Kind>' -ForEach @(
        @{ Title = 'Frieren S02E04 1080p'; Kind = 'episode' }
        @{ Title = '[SubsPlease] Frieren - 05 (1080p)'; Kind = 'episode' }
        @{ Title = '[Judas] Frieren (Season 01) [Batch]'; Kind = 'batch' }
        @{ Title = 'Frieren 01-28 1080p'; Kind = 'batch' }
        @{ Title = 'Frieren Complete 1080p'; Kind = 'batch' }
        @{ Title = 'Your Name 2016 BD 1080p'; Kind = '' }
    ) {
        InModuleScope DlScripts -Parameters @{ Title = $Title } { Get-AnimeReleaseKind -Title $Title } | Should -Be $Kind
    }

    It 'lets SxxExx win over batch words' {
        InModuleScope DlScripts { Get-AnimeReleaseKind -Title 'Series S01E02 Complete' } | Should -Be 'episode'
    }

    It 'reads the Chinese batch markers' {
        $title = 'Frieren ' + [char]0x5168 + [char]0x96C6
        InModuleScope DlScripts -Parameters @{ Title = $title } { Get-AnimeReleaseKind -Title $Title } | Should -Be 'batch'
    }
}

Describe 'Get-AnimeUploader' {
    It 'takes the leading group tag, else Unknown' {
        InModuleScope DlScripts { Get-AnimeUploader -Title '[Judas] Frieren' } | Should -Be 'Judas'
        InModuleScope DlScripts { Get-AnimeUploader -Title 'Frieren [Judas]' } | Should -Be 'Unknown'
    }
}

Describe 'Get-AnimeScore' {
    It 'adds the batch, dual audio and preferred bonuses to the seeders' {
        InModuleScope DlScripts { Get-AnimeScore -Kind 'batch' -Seeders 50 -DualAudio $true -Preferred $true } | Should -Be 1350
    }
    It 'takes 1000 off a single episode' {
        InModuleScope DlScripts { Get-AnimeScore -Kind 'episode' -Seeders 50 -DualAudio $false -Preferred $false } | Should -Be -950
    }
    It 'leaves a plain release at its seeders' {
        InModuleScope DlScripts { Get-AnimeScore -Kind '' -Seeders 50 -DualAudio $false -Preferred $false } | Should -Be 50
    }
}

Describe 'Get-AnimeCandidate' {
    It 'ranks a batch above a single episode with far more seeders' {
        $rows = @((New-Row -Title 'Frieren S01E01 1080p' -Seeders 900), (New-Row -Title 'Frieren Season 1 1080p' -Seeders 5))
        (Get-Candidates -Row $rows)[0].Name | Should -Be 'Frieren Season 1 1080p'
    }

    It 'matches the preferred uploader case-insensitively and adds 200' {
        $candidates = @(Get-Candidates -Row @((New-Row -Title '[JUDAS] Frieren 1080p' -Seeders 10), (New-Row -Title '[Other] Frieren 1080p' -Seeders 10)))
        $candidates[0].Uploader | Should -Be 'JUDAS'
        $candidates[0].Preferred | Should -BeTrue
        $candidates[0].Score | Should -Be 210
        $candidates[1].Preferred | Should -BeFalse
    }

    It 'adds 100 for dual audio, however it is spelled' {
        $candidate = (Get-Candidates -Row @(New-Row -Title 'Frieren Dual-Audio 1080p' -Seeders 10))[0]
        $candidate.DualAudio | Should -BeTrue
        $candidate.Score | Should -Be 110
    }

    It 'keeps the input order for equal scores and cuts to -Max' {
        $rows = @((New-Row -Title 'A one' -Seeders 5), (New-Row -Title 'B two' -Seeders 5), (New-Row -Title 'C three' -Seeders 5))
        (Get-Candidates -Row $rows).Name | Should -Be @('A one', 'B two', 'C three')
        @(Get-Candidates -Row $rows -Max 2).Count | Should -Be 2
    }

    It 'scores the captured nyaa page with the preferred batch first and single episodes last' {
        $rows = @(InModuleScope DlScripts -Parameters @{ Html = (Get-DlFixture -Area nyaa -Name 'search-frieren.html' -Raw) } { ConvertFrom-NyaaSearchHtml -Html $Html })
        $candidates = @(Get-Candidates -Row $rows -Preferred @('judas'))
        $candidates.Count | Should -Be 12
        $candidates[0].Uploader | Should -Be 'Judas'
        $candidates[0].Kind | Should -Be 'batch'
        $candidates[-1].Kind | Should -Be 'episode'
    }
}
