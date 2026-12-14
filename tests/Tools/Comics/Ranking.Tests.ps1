BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Results {
        param([string[]]$Names)
        $all = foreach ($name in $Names) {
            $html = Get-DlFixture -Area getcomics -Name $name -Raw
            InModuleScope DlScripts -Parameters @{ Html = $html } { ConvertFrom-GetComicsSearchHtml -Html $Html }
        }
        return @($all | ForEach-Object { $_ })
    }
    function script:Rank {
        param($Results, [string]$Query)
        $ranked = InModuleScope DlScripts -Parameters @{ Results = $Results; Query = $Query } { Select-ComicCandidate -Results $Results -Query $Query }
        return @($ranked | ForEach-Object { $_ })
    }
    $script:Hush = Get-Results 'search-batman-hush-p1.html', 'search-batman-hush-p2.html'
    $script:Watchmen = Get-Results 'search-watchmen-p1.html'
}

Describe 'Get-ComicSeriesName' {
    It '<t> -> <s>' -ForEach @(
        @{ t = 'Batman - Hush #23 - 29 (2024)'; s = 'Batman - Hush' }
        @{ t = 'Watchmen (Collection) (1986-2019)'; s = 'Watchmen' }
        @{ t = 'Saga Vol. 12 (TPB) (2025)'; s = 'Saga' }
        @{ t = 'Saga of the Swamp Thing Book 1 - 4 (TPB) (2009-2011)'; s = 'Saga of the Swamp Thing' }
        @{ t = 'Batman - The Complete Hush (2005)'; s = 'Batman - The Complete Hush' }
        @{ t = 'The Elektra Saga #1 - 4 (1984)'; s = 'The Elektra Saga' }
        @{ t = 'Invincible Universe - Battle Beast Vol. 2 - The Emissary (TPB) (2026)'; s = 'Invincible Universe - Battle Beast' }
    ) {
        InModuleScope DlScripts -Parameters @{ T = $t } { Get-ComicSeriesName -Title $T } | Should -Be $s
    }
}

Describe 'Select-ComicCandidate' {
    It 'picks the collection for "watchmen"' {
        (Rank $script:Watchmen 'watchmen')[0].Title | Should -Be 'Watchmen (Collection) (1986-2019)'
    }

    It 'picks the exact series with a range for "batman hush"' {
        $ranked = Rank $script:Hush 'batman hush'
        $ranked[0].Title | Should -Be 'Batman - Hush #23 - 29 (2024)'
        $ranked[0].Score | Should -Be 150
    }

    It 'keeps only results holding every query word' {
        $results = @(
            [pscustomobject]@{ Title = 'Batman - Hush (2019)'; Url = 'a' }
            [pscustomobject]@{ Title = 'Hush Money (2010)'; Url = 'b' })
        @((Rank $results 'batman hush').Url) | Should -Be @('a')
        (Rank $results 'nothing here').Count | Should -Be 0
        (Rank $results '!!!').Count | Should -Be 0
    }

    It 'ranks a Fan-Made post last, and ties go to the earlier result' {
        $results = @(
            [pscustomobject]@{ Title = 'Saga Fan-Made Collection (2020)'; Url = 'fan' }
            [pscustomobject]@{ Title = 'Saga (2012)'; Url = 'first' }
            [pscustomobject]@{ Title = 'Saga (2013)'; Url = 'second' })
        $ranked = Rank $results 'saga'
        @($ranked.Url) | Should -Be @('first', 'second', 'fan')
        $ranked[2].Score | Should -Be -150
    }
}

Describe 'Select-ComicSeriesPost' {
    It '--all takes the pick''s series only, oldest first' {
        $series = @(InModuleScope DlScripts -Parameters @{ Results = $script:Hush } { Select-ComicSeriesPost -Results $Results -Series 'Batman - Hush' })
        $series.Count | Should -BeGreaterThan 8
        $series[-1].Title | Should -Be 'Batman - Hush #23 - 29 (2024)'
        @($series | Where-Object { (InModuleScope DlScripts -Parameters @{ T = $_.Title } { Get-ComicSeriesName -Title $T }) -ne 'Batman - Hush' }).Count | Should -Be 0
        $positions = @($series | ForEach-Object { [array]::IndexOf(@($script:Hush.Url), $_.Url) })
        for ($i = 1; $i -lt $positions.Count; $i++) { $positions[$i] | Should -BeLessThan $positions[$i - 1] }
    }
}
