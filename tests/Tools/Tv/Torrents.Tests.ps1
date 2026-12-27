BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
    function script:New-Row {
        param([string]$Name, [int]$Seeders = 10, [long]$SizeBytes = 1GB)
        [pscustomobject]@{ Name = $Name; Magnet = "magnet:?xt=urn:btih:$Name"; Seeders = $Seeders; Leechers = 0; SizeBytes = $SizeBytes }
    }
}

Describe 'Test-TvTorrentSafe' {
    BeforeEach { InModuleScope DlScripts { Set-DlLogOption -Quiet:$true } }

    It 'accepts a normal release name' {
        Invoke-Module 'Test-TvTorrentSafe' @{ Name = 'Breaking.Bad.S01.1080p.BluRay.x265-RARBG' } | Should -BeTrue
    }

    It 'rejects <name>' -ForEach @(
        @{ name = 'Show S01E01 setup.exe' }
        @{ name = 'Show S01E01.mkv.zip' }
        @{ name = 'Show S01E01 .rar' }
        @{ name = 'Some Game CODEX' }
        @{ name = 'FitGirl Repack Show' }
        @{ name = 'Xbox Show S01' }
        @{ name = 'Photo Editor Keygen' }
        @{ name = 'Tool v1.2.3 Portable' }
        @{ name = 'Show Complete ebook epub' }
        @{ name = 'Show Manga Collection' }
        @{ name = 'Show S01 install.bat' }
    ) {
        Invoke-Module 'Test-TvTorrentSafe' @{ Name = $name } | Should -BeFalse
    }
}

Describe 'Get-TvTorrentScore' {
    It 'is the seeders for a name that says nothing' {
        Invoke-Module 'Get-TvTorrentScore' @{ Name = 'Some Show'; Seeders = 42 } | Should -Be 42
    }

    It 'scores <name> at <score>' -ForEach @(
        @{ name = 'Show Complete Series 1080p BluRay'; score = 10 + 2000 + 200 + 150 }
        @{ name = 'Show Season 1-5 720p'; score = 10 + 2000 + 100 }
        @{ name = 'Show Complete Season 2 WEB-DL'; score = 10 + 1800 + 120 }
        @{ name = 'Show S02 2160p WEBRip'; score = 10 + 1500 + 300 + 80 }
        @{ name = 'Show Season 1 1080p'; score = 10 + 1500 + 200 }
        @{ name = 'Show Season 1 to 7 1080p'; score = 10 + 2000 + 200 }
        @{ name = 'Show S02E05 1080p'; score = 10 - 800 + 200 }
        @{ name = 'Show S02E05 4K AMZN'; score = 10 - 800 + 300 + 80 }
    ) {
        Invoke-Module 'Get-TvTorrentScore' @{ Name = $name; Seeders = 10 } | Should -Be $score
    }
}

Describe 'Get-TvTorrentKind' {
    It 'tells <name> is "<kind>"' -ForEach @(
        @{ name = 'Show Complete Series 720p'; kind = 'complete-series' }
        @{ name = 'Show All Seasons'; kind = 'complete-series' }
        @{ name = 'Show Complete Collection'; kind = 'complete-series' }
        @{ name = 'Show S02 1080p'; kind = 'season-pack' }
        @{ name = 'Show Season 1 1080p'; kind = 'season-pack' }
        @{ name = 'Show S01E01-E03 720p'; kind = 'episode' }
        @{ name = 'Show S01-S07 720p'; kind = 'multi-season' }
        @{ name = 'Show Seasons 5 to 8'; kind = 'multi-season' }
        @{ name = 'Show Season 3 Complete'; kind = 'season-pack' }
        @{ name = 'Show S02E05 1080p'; kind = 'episode' }
        @{ name = 'Show 1080p'; kind = '' }
    ) {
        Invoke-Module 'Get-TvTorrentKind' @{ Name = $name } | Should -Be $kind
    }
}

Describe 'Get-TvTorrentCandidate' {
    BeforeEach { InModuleScope DlScripts { Set-DlLogOption -Quiet:$true } }

    It 'drops unsafe and tiny names, ranks by score and keeps the API order on ties' {
        $rows = @(
            (New-Row 'Show S01E01 1080p' 500), (New-Row 'Show Season 1 S01 720p' 20), (New-Row 'Show Season 2 S02 720p' 20),
            (New-Row 'Show Game CODEX' 900), (New-Row 'ab' 900)
        )
        $found = @(Invoke-Module 'Get-TvTorrentCandidate' @{ Row = $rows; Query = 'Show'; Max = 10 })
        @($found | ForEach-Object { $_.Name }) | Should -Be @('Show Season 1 S01 720p', 'Show Season 2 S02 720p', 'Show S01E01 1080p')
        $found[0].Kind | Should -Be 'season-pack'
        $found[0].Size | Should -Be '1.00 GB'
        $found[0].Order | Should -Be 2
    }

    It 'keeps only the best -Max' {
        $rows = 1..5 | ForEach-Object { New-Row "Show S0$_ 720p" $_ }
        @(Invoke-Module 'Get-TvTorrentCandidate' @{ Row = $rows; Query = 'Show'; Max = 2 }).Count | Should -Be 2
    }

    It 'puts the multi-season pack first in the real Breaking Bad search' {
        $rows = @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area piratebay -Name 'search-breaking-bad.json' -Raw) } { ConvertFrom-PirateBayJson -Json $Json })
        $found = @(Invoke-Module 'Get-TvTorrentCandidate' @{ Row = $rows; Query = 'Breaking Bad'; Max = 50 })
        $found[0].Name | Should -BeLike 'Breaking Bad (2008) Season 1-5 S01-S05*'
        $found[0].Kind | Should -Be 'multi-season'
        $found[0].Match | Should -Be 2
        $found[0].Magnet | Should -BeLike 'magnet:?xt=urn:btih:*'
    }

    It 'ranks the real Cold Case names above every Cold Case Files and the 1-7 pack first' {
        $rows = @(
            (New-Row 'Cold Case Files 2017 Season 4 Complete 1080p HULU WEB-DL x264 [i_c]' 300),
            (New-Row 'Cold Case Files S02E05 1080p' 900),
            (New-Row 'Cold Case 2003 Season 1 Complete 720p WEBRip x264 [i_c]' 50),
            (New-Row 'Cold Case - Season 1 to 7 - Mp4 x264 AC3 1080p' 11)
        )
        $found = @(Invoke-Module 'Get-TvTorrentCandidate' @{ Row = $rows; Query = 'Cold Case'; Max = 10 })
        $found[0].Name | Should -BeLike 'Cold Case - Season 1 to 7*'
        $found[0].Kind | Should -Be 'multi-season'
        $found[1].Name | Should -BeLike 'Cold Case 2003*'
        @($found | Select-Object -Skip 2 | ForEach-Object { $_.Match }) | Should -Be @(1, 1)
    }

    It 'ranks a pack of The Office US above a single episode of it' {
        $rows = @((New-Row 'The Office S01E01 1080p' 500), (New-Row 'The Office US S01-S09 1080p' 20))
        $found = @(Invoke-Module 'Get-TvTorrentCandidate' @{ Row = $rows; Query = 'The Office'; Max = 10 })
        $found[0].Name | Should -Be 'The Office US S01-S09 1080p'
    }

    It 'still ranks a pack of a longer show name above single episodes of the right show' {
        $rows = @((New-Row 'Daredevil S01E01 1080p' 100), (New-Row 'Marvels Daredevil S01 1080p' 100))
        $found = @(Invoke-Module 'Get-TvTorrentCandidate' @{ Row = $rows; Query = 'Daredevil'; Max = 10 })
        $found[0].Name | Should -Be 'Marvels Daredevil S01 1080p'
    }

    It 'returns nothing for no rows' {
        @(Invoke-Module 'Get-TvTorrentCandidate' @{ Row = @(); Query = 'Show'; Max = 5 }).Count | Should -Be 0
    }
}
