BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'ConvertFrom-AppneticaSearchJson' {
    It 'parses the games with their publication type, in the site order' {
        $games = @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area appnetica -Name 'search-elden-ring.json' -Raw) } { ConvertFrom-AppneticaSearchJson -Json $Json })
        $games.Count | Should -Be 2
        $games[0].Title | Should -Be 'ELDEN RING'
        $games[0].Slug | Should -Be 'elden-ring-steam-dec'
        $games[0].PublicationType | Should -Be 'dec'
        $games[1].Slug | Should -Be 'elden-ring-steam'
        $games[1].PublicationType | Should -Be 'steam_folder'
        $games[1].Url | Should -Be 'https://appnetica.com/games/elden-ring-steam'
    }

    It 'gives nothing for a search without results' {
        @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area appnetica -Name 'search-empty.json' -Raw) } { ConvertFrom-AppneticaSearchJson -Json $Json }).Count | Should -Be 0
    }

    It 'throws when the answer has no results node' {
        { InModuleScope DlScripts { ConvertFrom-AppneticaSearchJson -Json '{"type":"data","nodes":[{"type":"skip"}]}' } } | Should -Throw '*no results node*'
    }
}

Describe 'ConvertFrom-AppneticaGameHtml' {
    It 'finds the .torrent link on a page and makes it absolute' {
        $url = InModuleScope DlScripts -Parameters @{ Html = (Get-DlFixture -Area appnetica -Name 'game-hades-ii.html' -Raw) } { ConvertFrom-AppneticaGameHtml -Html $Html }
        $url | Should -Be 'https://appnetica.com/file/02ktefgfmih2czj?game=d9edlr9qx2x17fx'
    }

    It 'finds a link that is not in an href, and uses the given base URL' {
        $url = InModuleScope DlScripts { ConvertFrom-AppneticaGameHtml -Html 'onclick="go(&quot;/file/abc123?game=def456&quot;)"' -BaseUrl 'https://x.test/' }
        $url | Should -Be 'https://x.test/file/abc123?game=def456'
    }

    It 'gives $null for a page without a link' {
        InModuleScope DlScripts { ConvertFrom-AppneticaGameHtml -Html '<html>403 unavailable</html>' } | Should -BeNullOrEmpty
    }
}

Describe 'Connect-Appnetica' {
    BeforeEach {
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Handler = New-DlFakeHandler
        $script:GrantCookie = $false
        # The fake handler reads no Set-Cookie header, so a successful login puts the cookie in the jar here.
        Mock -ModuleName DlScripts New-DlHttpClientHandler {
            if ($script:GrantCookie) { $CookieContainer.Add([System.Net.Cookie]::new('pb_auth', 'token', '/', 'appnetica.com')) }
            $script:Handler
        }
    }

    It 'posts the email and password as a form and returns the session once pb_auth is set' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text '{"type":"success"}'))
        $script:GrantCookie = $true
        $session = InModuleScope DlScripts { Connect-Appnetica -Email 'me@example.test' -Password 'p&ss word' }
        $session.Cookies.GetCookies([uri]'https://appnetica.com')['pb_auth'].Value | Should -Be 'token'
        $request = $script:Handler.GetRequests()[0]
        $request.Method | Should -Be 'POST'
        $request.Uri | Should -Be 'https://appnetica.com/auth?/login'
        $request.Body | Should -Match 'email=me%40example.test'
        $request.Body | Should -Match 'password=p%26ss%20word'
    }

    It 'throws, without the password, when no pb_auth cookie comes back' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text '{"type":"failure"}'))
        $failure = $null
        try { InModuleScope DlScripts { Connect-Appnetica -Email 'me@example.test' -Password 'hunter2' } } catch { $failure = $_.Exception.Message }
        $failure | Should -BeLike '*no pb_auth cookie*dl credential set appnetica*'
        $failure | Should -Not -BeLike '*hunter2*'
    }

    It 'wraps a failed login request' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 400 -Text 'bad'))
        { InModuleScope DlScripts { Connect-Appnetica -Email 'a' -Password 'b' } } | Should -Throw '*Appnetica login failed*400*'
    }
}

Describe 'Search-Appnetica, Get-AppneticaDownloadUrl and Get-AppneticaTorrent' {
    BeforeEach {
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Handler = New-DlFakeHandler
        $script:Session = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } { New-DlHttpSession -Handler $Handler }
    }

    It 'asks the search data endpoint with the term encoded' {
        # The route matches the URI as sent; the recorded one is shown unescaped.
        $sent = [regex]::Escape('GET https://appnetica.com/search/__data.json?term=elden+ring+%26+co&x-sveltekit-invalidated=011') + '\n'
        $script:Handler.AddRoute($sent, (New-DlFakeResponse -Text (Get-DlFixture -Area appnetica -Name 'search-elden-ring.json' -Raw)))
        $games = @(InModuleScope DlScripts -Parameters @{ S = $script:Session } { Search-Appnetica -Session $S -Query 'elden ring & co' })
        @($script:Handler.GetRequests()).Count | Should -Be 1
        $games.Count | Should -Be 2
    }

    It 'reads the link off the game page' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text (Get-DlFixture -Area appnetica -Name 'game-hades-ii.html' -Raw)))
        InModuleScope DlScripts -Parameters @{ S = $script:Session } { Get-AppneticaDownloadUrl -Session $S -GameUrl 'https://appnetica.com/games/hades-ii-steam' } | Should -BeLike 'https://appnetica.com/file/02ktefgfmih2czj*'
    }

    It 'returns the torrent bytes untouched' {
        $script:Handler.Enqueue((New-DlFakeResponse -Bytes ([byte[]](100, 52, 58, 0, 255))))
        $bytes = InModuleScope DlScripts -Parameters @{ S = $script:Session } { , (Get-AppneticaTorrent -Session $S -Url 'https://appnetica.com/file/a?game=b') }
        $bytes | Should -Be @(100, 52, 58, 0, 255)
    }
}
