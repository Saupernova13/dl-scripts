BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-Info {
        param($Series, [string]$Number, [string]$Label, [string]$Shelf, [int]$Pages)
        $chapter = [pscustomobject]@{ Id = "id$Number"; Label = $Label; NumberText = $Number; IsSpecial = (-not $Number) }
        InModuleScope DlScripts -Parameters @{ Series = $Series; Chapter = $chapter; Shelf = $Shelf; Pages = $Pages } {
            New-MangaComicInfo -Series $Series -Chapter $Chapter -Shelf $Shelf -PageCount $Pages
        }
    }
    $script:Series = InModuleScope DlScripts -Parameters @{ Html = (Get-DlFixture -Area weebcentral -Name 'series.html' -Raw) } {
        ConvertFrom-WeebCentralSeriesHtml -Html $Html -Id '01J76XYDMWWJX3T4BFWR84FQQK'
    }
}

Describe 'New-MangaComicInfo' {
    It 'carries the series metadata and is well-formed' {
        $info = ([xml](New-Info $script:Series '319' 'Chapter 319' 'Webtoons' 20)).ComicInfo
        $info.Series | Should -Be 'Omniscient Reader'
        $info.Number | Should -Be '319'
        $info.Title | Should -Be 'Chapter 319'
        $info.Writer | Should -Be 'Sing-Shong, UMI'
        $info.Genre | Should -Match 'Action'
        $info.Year | Should -Be '2020'
        $info.LanguageISO | Should -Be 'en'
        $info.Manga | Should -Be 'No'
        $info.Web | Should -Be 'https://weebcentral.com/series/01J76XYDMWWJX3T4BFWR84FQQK'
        $info.PageCount | Should -Be '20'
    }

    It 'reads right to left on the Manga shelf and omits Number for specials' {
        $info = ([xml](New-Info $script:Series '' 'Side Story' 'Manga' 3)).ComicInfo
        $info.Manga | Should -Be 'YesAndRightToLeft'
        $info.SelectSingleNode('Number') | Should -BeNullOrEmpty
    }

    It 'escapes markup in the summary' {
        $series = $script:Series.PSObject.Copy()
        $series.Description = 'Fish & Chips <b>"quoted"</b>'
        $xml = New-Info $series '1' 'Chapter 1' 'Manga' 1
        $xml | Should -Match 'Fish &amp; Chips &lt;b&gt;'
        ([xml]$xml).ComicInfo.Summary | Should -Be 'Fish & Chips <b>"quoted"</b>'
    }

    It 'leaves out elements that have no value and drops control characters' {
        $series = [pscustomobject]@{ Title = "A$([char]1)B"; Description = ''; Year = $null; Authors = @(); Tags = @(); Url = '' }
        $info = ([xml](New-Info $series '2' 'Chapter 2' 'Manhwa' 5)).ComicInfo
        $info.Series | Should -Be 'AB'
        foreach ($name in 'Summary', 'Year', 'Writer', 'Genre', 'Web') {
            $info.SelectSingleNode($name) | Should -BeNullOrEmpty
        }
    }
}
