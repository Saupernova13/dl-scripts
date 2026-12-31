BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'ConvertFrom-PirateBayJson' {
    BeforeAll {
        $script:Rows = @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area piratebay -Name 'search-breaking-bad.json' -Raw) } { ConvertFrom-PirateBayJson -Json $Json })
    }

    It 'parses every row of the answer, in the API order' {
        $script:Rows.Count | Should -Be 10
        $script:Rows[0].Name | Should -BeLike 'Breaking Bad (2008) Season 1-5 S01-S05*'
        $script:Rows[3].Name | Should -BeLike 'Breaking Bad Season 1 Complete 720p*'
    }

    It 'reads id, info hash, seeders, leechers and the size in bytes as numbers' {
        $row = $script:Rows[0]
        $row.Id | Should -Be '41852823'
        $row.InfoHash | Should -Be 'B43DF67A93863EA91F2F773F00361072DA771DD3'
        $row.Seeders | Should -Be 482
        $row.Seeders | Should -BeOfType [int]
        $row.Leechers | Should -Be 756
        $row.SizeBytes | Should -Be 150389060754
    }

    It 'builds the magnet with the info hash, the encoded name and the five trackers' {
        $magnet = $script:Rows[3].Magnet
        $magnet | Should -BeLike 'magnet:?xt=urn:btih:*&dn=Breaking+Bad+Season+1+Complete*'
        ([regex]::Matches($magnet, '&tr=')).Count | Should -Be 5
        $magnet | Should -BeLike '*&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce*'
        $magnet | Should -BeLike '*&tr=udp%3A%2F%2Fopen.stealth.si%3A80%2Fannounce'
    }

    It 'treats the "no results" row, an empty answer and [] as nothing' {
        @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area piratebay -Name 'search-empty.json' -Raw) } { ConvertFrom-PirateBayJson -Json $Json }).Count | Should -Be 0
        @(InModuleScope DlScripts { ConvertFrom-PirateBayJson -Json '' }).Count | Should -Be 0
        @(InModuleScope DlScripts { ConvertFrom-PirateBayJson -Json '[]' }).Count | Should -Be 0
    }

    It 'skips a row without a name or info hash' {
        $json = '[{"id":"1","name":"","info_hash":"AA","seeders":"1","leechers":"0","size":"5"},{"id":"2","name":"x y z","info_hash":"BB","seeders":"3","leechers":"0","size":"5"}]'
        $rows = @(InModuleScope DlScripts -Parameters @{ Json = $json } { ConvertFrom-PirateBayJson -Json $Json })
        $rows.Count | Should -Be 1
        $rows[0].InfoHash | Should -Be 'BB'
    }
}

Describe 'Search-PirateBay' {
    AfterEach { Reset-DlFakeHttp }

    It 'asks apibay for the TV category with the query encoded' {
        $http = Use-DlFakeHttp
        # The route matches the URI as sent; the recorded one is shown unescaped.
        $sent = [regex]::Escape('GET https://apibay.org/q.php?q=Breaking+Bads+%26+co&cat=200') + '\n'
        $http.AddRoute($sent, (New-DlFakeResponse -Text (Get-DlFixture -Area piratebay -Name 'search-breaking-bad.json' -Raw)))
        $rows = @(InModuleScope DlScripts { Search-PirateBay -Query "Breaking Bad's & co" })
        @($http.GetRequests()).Count | Should -Be 1
        $rows.Count | Should -Be 10
    }
}
