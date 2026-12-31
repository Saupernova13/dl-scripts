# Offline tests for the getcomics.org client. The fixtures are captures of the real pages with
# scripts and ads stripped.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Read-Page { param([string]$Name) Get-DlFixture -Area getcomics -Name $Name -Raw }
    function script:Parse-Search {
        param([string]$Html)
        $rows = InModuleScope DlScripts -Parameters @{ Html = $Html } { ConvertFrom-GetComicsSearchHtml -Html $Html }
        return @($rows | ForEach-Object { $_ })
    }
    function script:Parse-Post {
        param([string]$Html, [string]$Url = 'u')
        InModuleScope DlScripts -Parameters @{ Html = $Html; Url = $Url } { ConvertFrom-GetComicsPostHtml -Html $Html -Url $Url }
    }
}

Describe 'ConvertFrom-GetComicsSearchHtml' {
    It 'parses the result links and decodes the titles, dashes as " - "' {
        $page1 = Parse-Search (Read-Page 'search-batman-hush-p1.html')
        $page1.Count | Should -Be 12
        (Parse-Search (Read-Page 'search-batman-hush-p2.html')).Count | Should -Be 7
        $page1[0].Title | Should -Be 'Batman - Hush #23 - 29 (2024)'
        $page1[0].Url | Should -Be 'https://getcomics.org/dc/batman-hush-23-29-2024/'
    }

    It 'returns nothing for a page without results or an empty page' {
        (Parse-Search '<html></html>').Count | Should -Be 0
        (Parse-Search '').Count | Should -Be 0
    }
}

Describe 'Test-GetComicsNextPage' {
    It 'is true only when the next page is linked' {
        InModuleScope DlScripts -Parameters @{ Html = (Read-Page 'search-batman-hush-p1.html') } { Test-GetComicsNextPage -Html $Html -Page 1 } | Should -BeTrue
        InModuleScope DlScripts -Parameters @{ Html = (Read-Page 'search-batman-hush-p2.html') } { Test-GetComicsNextPage -Html $Html -Page 2 } | Should -BeFalse
    }
}

Describe 'Search-GetComics' {
    AfterEach { Reset-DlFakeHttp }

    It 'asks for the page url, with plus signs for spaces, and reports whether there is a next page' {
        $http = Use-DlFakeHttp
        $http.AddRoute('.', (New-DlFakeResponse -Text (Read-Page 'search-batman-hush-p1.html')))
        $first = InModuleScope DlScripts { Search-GetComics -Query 'batman hush' }
        $second = InModuleScope DlScripts { Search-GetComics -Query 'batman hush' -Page 2 }
        @($http.GetRequests()).Uri | Should -Be @('https://getcomics.org/?s=batman+hush', 'https://getcomics.org/page/2/?s=batman+hush')
        @($first.Results).Count | Should -Be 12
        $first.HasNext | Should -BeTrue
        $second.HasNext | Should -BeFalse
    }
}

Describe 'ConvertFrom-GetComicsPostHtml' {
    It 'reads the main server layout' {
        $post = Parse-Post (Read-Page 'post-main-server-elektra-saga.html')
        $post.Title | Should -Be 'The Elektra Saga #1 - 4 (1984)'
        $post.Size | Should -Be '242 MB'
        @($post.Items).Count | Should -Be 1
        $post.Items[0].DlsUrl | Should -Match '^https://getcomics\.org/dls/'
        $post.Items[0].SizeBytes | Should -Be (242MB)
    }

    It 'reads the volume list layout, PIXELDRAIN links only' {
        $post = Parse-Post (Read-Page 'post-volume-list-swamp-thing.html')
        $post.Size | Should -Be '2.4 GB'
        @($post.Items).Count | Should -Be 4
        $post.Items[0].Label | Should -Be 'Saga of the Swamp Thing Vol. 1 (2009) (590 MB)'
        $post.Items[0].SizeBytes | Should -Be (590MB)
        $post.Items[1].Label | Should -Be 'Saga of the Swamp Thing Vol. 2 (2009) (643 MB)'
        @($post.Items | Where-Object { $_.DlsUrl -notmatch '^https://getcomics\.org/dls/' }).Count | Should -Be 0
    }

    It 'falls back to the "Link 1" main-server link when a volume has no pixeldrain mirror' {
        $html = '<h1 class="post-title">W</h1><ul><li><strong>Watchmen #1 &#8211; 12 (1986) (509 MB) :<br /><a rel="nofollow" href="https://getcomics.org/dls/AAA" target="_blank"><span style="color: #ff0000;">Link 1</span></a> |<a rel="nofollow" href="https://getcomics.org/dls/BBB"><span>Link 2</span></a> | <a href="https://yadi.sk/d/x"><span>YanDisk</span></a></strong></li></ul>'
        $post = Parse-Post $html
        @($post.Items).Count | Should -Be 1
        $post.Items[0].DlsUrl | Should -Be 'https://getcomics.org/dls/AAA'
        $post.Items[0].Label | Should -Be 'Watchmen #1 - 12 (1986) (509 MB)'
    }

    It 'prefers the PIXELDRAIN link over Link 1 in the same volume' {
        $html = '<h1 class="post-title">W</h1><ul><li>V1 (10 MB) :<br /><a href="https://getcomics.org/dls/MAIN"><span>Link 1</span></a> | <a href="https://getcomics.org/dls/PIXEL"><span>PIXELDRAIN</span></a></li></ul>'
        (Parse-Post $html).Items[0].DlsUrl | Should -Be 'https://getcomics.org/dls/PIXEL'
    }

    It 'finds no items when only external hosts are offered' {
        $html = '<h1 class="post-title">X</h1><ul><li>X Vol. 1 (10 MB) :<br /><a href="https://datanodes.to/a"><span>DATANODES</span></a> | <a href="https://mega.nz/b"><span>MEGA</span></a></li></ul>'
        @((Parse-Post $html).Items).Count | Should -Be 0
    }

    It 'gives a zero size to a volume without one' {
        $html = '<h1 class="post-title">X</h1><ul><li>X Vol. 1 :<br /><a href="https://getcomics.org/dls/A"><span>PIXELDRAIN</span></a></li></ul>'
        (Parse-Post $html).Items[0].SizeBytes | Should -Be 0
    }
}

Describe 'Get-GetComicsPost' {
    AfterEach { Reset-DlFakeHttp }

    It 'reads a post by url' {
        $http = Use-DlFakeHttp
        $http.AddRoute('^GET https://getcomics\.org/x/\n', (New-DlFakeResponse -Text (Read-Page 'post-main-server-elektra-saga.html')))
        $post = InModuleScope DlScripts { Get-GetComicsPost -Url 'https://getcomics.org/x/' }
        $post.Url | Should -Be 'https://getcomics.org/x/'
        $post.Title | Should -Be 'The Elektra Saga #1 - 4 (1984)'
    }
}

Describe 'Resolve-GetComicsLink' {
    BeforeEach { $script:Http = Use-DlFakeHttp }
    AfterEach { Reset-DlFakeHttp }

    It 'returns the redirect target' {
        $script:Http.AddRoute('^GET https://getcomics\.org/dls/x\n', (New-DlFakeResponse -Status 302 -Location 'https://pixeldrain.com/u/GHyEmhQX'))
        InModuleScope DlScripts { Resolve-GetComicsLink -DlsUrl 'https://getcomics.org/dls/x' } | Should -Be 'https://pixeldrain.com/u/GHyEmhQX'
        @($script:Http.GetRequests()).Count | Should -Be 1
    }

    It 'fails when the link does not redirect' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Text 'a page'))
        { InModuleScope DlScripts { Resolve-GetComicsLink -DlsUrl 'https://getcomics.org/dls/x' } } | Should -Throw '*did not redirect*'
    }
}
