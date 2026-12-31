BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Rows {
        InModuleScope DlScripts -Parameters @{ Html = (Get-DlFixture -Area nyaa -Name 'search-overlord.html' -Raw) } { ConvertFrom-NyaaSearchHtml -Html $Html }
    }
}

Describe 'ConvertFrom-NyaaSearchHtml' {
    BeforeAll { $script:Rows = @(Get-Rows) }

    It 'parses every row of the page' {
        $script:Rows.Count | Should -Be 7
    }

    It 'reads id, title, links, size, date, seeders and leechers' {
        $row = $script:Rows | Where-Object Id -eq '1886021'
        $row.Title | Should -Be '[Unpaid Ferryman] Overlord (Manga) (2016-2024) (Digital) (danke-Empire, Ushi, Kaos)'
        $row.Url | Should -Be 'https://nyaa.si/view/1886021'
        $row.TorrentUrl | Should -Be 'https://nyaa.si/download/1886021.torrent'
        $row.Seeders | Should -Be 30
        $row.Leechers | Should -Be 2
        $row.Size | Should -Match 'MiB|GiB'
        $row.SizeBytes | Should -BeGreaterThan 1MB
        $row.Date | Should -Match '^\d{4}-\d\d-\d\d \d\d:\d\d$'
        $row.Magnet | Should -Match '^magnet:\?xt=urn:btih:[0-9a-f]+&dn='
    }

    It 'converts the size text to bytes' {
        $row = $script:Rows | Where-Object Id -eq '1694456'
        $row.Size | Should -Be '240.7 MiB'
        $row.SizeBytes | Should -Be ([long][Math]::Round(240.7 * 1MB))
    }

    It 'skips a row that has no magnet link and parses an empty page to nothing' {
        $html = '<table><tr class="default"><td><a href="/view/5" title="x">x</a></td><td class="text-center">1 MiB</td></tr></table>'
        @(InModuleScope DlScripts -Parameters @{ Html = $html } { ConvertFrom-NyaaSearchHtml -Html $Html }).Count | Should -Be 0
        @(InModuleScope DlScripts { ConvertFrom-NyaaSearchHtml -Html '' }).Count | Should -Be 0
    }
}

Describe 'Search-Nyaa' {
    BeforeEach {
        $script:Http = Use-DlFakeHttp
        $script:Page = New-DlFakeResponse -Text (Get-DlFixture -Area nyaa -Name 'search-overlord.html' -Raw)
    }
    AfterEach { Reset-DlFakeHttp }

    It 'asks for the category sorted by seeders, descending, with the query escaped' {
        # The route matches the URI as sent; the recorded one is shown unescaped.
        $sent = [regex]::Escape('GET https://nyaa.si/?f=0&c=3_1&q=berserk%20%26%20co&s=seeders&o=desc') + '\n'
        $script:Http.AddRoute($sent, $script:Page)
        $rows = InModuleScope DlScripts { Search-Nyaa -Query 'berserk & co' -Category '3_1' }
        @($script:Http.GetRequests()).Count | Should -Be 1
        @($rows).Count | Should -Be 7
    }

    It 'passes the sort and the page' {
        $script:Http.AddRoute('.', $script:Page)
        InModuleScope DlScripts { Search-Nyaa -Query 'x' -Category '1_2' -Sort size -Page 3 } | Out-Null
        @($script:Http.GetRequests()).Uri | Should -Be @('https://nyaa.si/?f=0&c=1_2&q=x&s=size&o=desc&p=3')
    }

    It 'passes the trust filter' {
        $script:Http.AddRoute('.', $script:Page)
        InModuleScope DlScripts { Search-Nyaa -Query 'x' -Category '0_0' -Filter 2 } | Out-Null
        @($script:Http.GetRequests()).Uri | Should -Be @('https://nyaa.si/?f=2&c=0_0&q=x&s=seeders&o=desc')
    }

    It 'rejects a malformed category' {
        { InModuleScope DlScripts { Search-Nyaa -Query 'x' -Category 'anime' } } | Should -Throw
    }
}

Describe 'Get-NyaaFileList' {
    BeforeEach { $script:Http = Use-DlFakeHttp }
    AfterEach { Reset-DlFakeHttp }

    It 'lists the files of a cbz pack with their sizes' {
        $script:Http.AddRoute('^GET https://nyaa\.si/view/2055077\n', (New-DlFakeResponse -Text (Get-DlFixture -Area nyaa -Name 'view-manga.html' -Raw)))
        $files = @(InModuleScope DlScripts { Get-NyaaFileList -Id '2055077' })
        $files.Count | Should -Be 19
        $files[0].Name | Should -Be 'Overlord v01 (2016) (Digital) (danke-Empire).cbz'
        $files[0].Size | Should -Be '88.4 MiB'
    }

    It 'lists the files of an epub pack' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Text (Get-DlFixture -Area nyaa -Name 'view-novel.html' -Raw)))
        @(InModuleScope DlScripts { Get-NyaaFileList -Id '1694456' }).Count | Should -Be 36
    }

    It 'returns nothing for a page without a file list' {
        @(InModuleScope DlScripts { ConvertFrom-NyaaFileListHtml -Html '<html></html>' }).Count | Should -Be 0
    }
}
