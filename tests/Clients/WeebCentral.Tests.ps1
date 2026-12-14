BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Html { param([string]$Name) Get-DlFixture -Area weebcentral -Name $Name -Raw }
    function script:Invoke-Parse {
        param([string]$Function, [hashtable]$Arguments)
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
}

Describe 'Weeb Central search' {
    It 'parses the result link and title' {
        $rows = @(Invoke-Parse 'ConvertFrom-WeebCentralSearchHtml' @{ Html = (Get-Html 'search.html') })
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be '01J76XYDMWWJX3T4BFWR84FQQK'
        $rows[0].Title | Should -Be 'Omniscient Reader'
        $rows[0].Url | Should -Be 'https://weebcentral.com/series/01J76XYDMWWJX3T4BFWR84FQQK'
    }

    It 'posts the query as the text form field with the htmx header' {
        $script:Asked = @{}
        Mock -ModuleName DlScripts Invoke-DlHttp { $script:Asked.Uri = $Uri; $script:Asked.Form = $Form; $script:Asked.Headers = $Headers; Get-DlFixture -Area weebcentral -Name 'search.html' -Raw }
        $rows = @(InModuleScope DlScripts { Search-WeebCentral -Query 'omniscient reader' })
        $rows[0].Id | Should -Be '01J76XYDMWWJX3T4BFWR84FQQK'
        $script:Asked.Uri | Should -Be 'https://weebcentral.com/search/simple?location=main'
        $script:Asked.Form.text | Should -Be 'omniscient reader'
        $script:Asked.Headers['HX-Request'] | Should -Be 'true'
    }
}

Describe 'Weeb Central series page' {
    BeforeAll {
        $script:Series = Invoke-Parse 'ConvertFrom-WeebCentralSeriesHtml' @{ Html = (Get-Html 'series.html'); Id = '01J76XYDMWWJX3T4BFWR84FQQK' }
    }

    It 'reads the title, type, status, year and people' {
        $script:Series.Title | Should -Be 'Omniscient Reader'
        $script:Series.Type | Should -Be 'Manhwa'
        $script:Series.Status | Should -Be 'Ongoing'
        $script:Series.Year | Should -Be 2020
        $script:Series.Authors | Should -Be @('Sing-Shong', 'UMI')
        $script:Series.Tags | Should -Contain 'Action'
        $script:Series.Url | Should -Be 'https://weebcentral.com/series/01J76XYDMWWJX3T4BFWR84FQQK'
    }

    It 'reads the description as plain text' {
        $script:Series.Description | Should -Match '^Back then, Dok-Ja'
        $script:Series.Description | Should -Not -Match '<'
    }

    It 'fetches the series page by id' {
        Mock -ModuleName DlScripts Invoke-DlHttp { $script:AskedUri = $Uri; Get-DlFixture -Area weebcentral -Name 'series.html' -Raw }
        (InModuleScope DlScripts { Get-WeebCentralSeries -Id 'ABC' }).Title | Should -Be 'Omniscient Reader'
        $script:AskedUri | Should -Be 'https://weebcentral.com/series/ABC'
    }
}

Describe 'Weeb Central chapter list' {
    BeforeAll {
        $script:Chapters = @(Invoke-Parse 'ConvertFrom-WeebCentralChapterHtml' @{ Html = (Get-Html 'chapters.html') })
    }

    It 'returns ascending order with numbers, decimals and specials' {
        $script:Chapters.Count | Should -Be 7
        @($script:Chapters.Label) | Should -Be @('Chapter 0', 'Chapter 1', 'Side Story', 'Chapter 100.5', 'Chapter 317', 'Chapter 318', 'Chapter 319')
        $script:Chapters[0].Number | Should -Be 0
        $script:Chapters[0].IsSpecial | Should -BeFalse
        $script:Chapters[2].IsSpecial | Should -BeTrue
        $script:Chapters[3].NumberText | Should -Be '100.5'
        $script:Chapters[6].Id | Should -Be '01M9EPRMQBR1023V9R6Y57RMF4'
    }

    It 'accepts the Chapter/Episode/Ch./Ep. label styles' {
        $html = '<a href="/chapters/AAA1"> <span class="">Ep. 12</span></a><a href="/chapters/BBB2"> <span class="">Episode 3.5</span></a><a href="/chapters/CCC3"> <span class="">Chapter 7 - Extra</span></a>'
        $chapters = @(Invoke-Parse 'ConvertFrom-WeebCentralChapterHtml' @{ Html = $html })
        @($chapters | Where-Object { -not $_.IsSpecial }).Count | Should -Be 2
        ($chapters | Where-Object Id -eq 'BBB2').NumberText | Should -Be '3.5'
        ($chapters | Where-Object Id -eq 'CCC3').IsSpecial | Should -BeTrue
    }

    It 'fetches the full chapter list of a series' {
        Mock -ModuleName DlScripts Invoke-DlHttp { $script:AskedUri = $Uri; Get-DlFixture -Area weebcentral -Name 'chapters.html' -Raw }
        @(InModuleScope DlScripts { Get-WeebCentralChapterList -SeriesId 'ABC' }).Count | Should -Be 7
        $script:AskedUri | Should -Be 'https://weebcentral.com/series/ABC/full-chapter-list'
    }
}

Describe 'Weeb Central page images' {
    It 'extracts the page urls in order' {
        $urls = @(Invoke-Parse 'ConvertFrom-WeebCentralImageHtml' @{ Html = (Get-Html 'images.html') })
        $urls.Count | Should -Be 20
        $urls[0] | Should -Be 'https://scans.lastation.us/manga/Omniscient-Readers-Viewpoint/0319-001.png'
        $urls[19] | Should -Be 'https://scans.lastation.us/manga/Omniscient-Readers-Viewpoint/0319-020.png'
    }

    It 'ignores relative and non-image sources and drops duplicates' {
        $html = '<img src="/static/images/broken_image.jpg"><img src="https://x.test/a.jpg"><img src="https://x.test/a.jpg"><img src="https://x.test/page"><img src="https://x.test/b.webp?v=1">'
        @(Invoke-Parse 'ConvertFrom-WeebCentralImageHtml' @{ Html = $html }) | Should -Be @('https://x.test/a.jpg', 'https://x.test/b.webp?v=1')
    }

    It 'fetches a chapter''s images as a long strip' {
        Mock -ModuleName DlScripts Invoke-DlHttp { $script:AskedUri = $Uri; Get-DlFixture -Area weebcentral -Name 'images.html' -Raw }
        @(InModuleScope DlScripts { Get-WeebCentralImageUrl -ChapterId 'CH1' }).Count | Should -Be 20
        $script:AskedUri | Should -Be 'https://weebcentral.com/chapters/CH1/images?is_prev=False&current_page=1&reading_style=long_strip'
    }

    It 'downloads one image as bytes and refuses an empty one' {
        Mock -ModuleName DlScripts Invoke-DlHttp { , ([byte[]](1, 2, 3)) }
        $bytes = InModuleScope DlScripts { , (Get-WeebCentralImageBytes -Uri 'https://x.test/a.png') }
        , $bytes | Should -BeOfType ([byte[]])
        $bytes | Should -Be @(1, 2, 3)
        Mock -ModuleName DlScripts Invoke-DlHttp { , ([byte[]]@()) }
        { InModuleScope DlScripts { Get-WeebCentralImageBytes -Uri 'https://x.test/a.png' } } | Should -Throw '*came back empty*'
    }
}
