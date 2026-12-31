# Tests for Clients/RetroGameTalk.ps1 - search and link discovery on The Repo.
#
# A fake HTTP server answers; every URL and regex below is the production path.
# Fixtures under tests/fixtures/rom/ are trimmed captures of real Repo pages. Which result and
# which link the tool takes is tested with the rom tool.
#
# The live suite (real HTTP) is tagged 'Live' and skipped by default.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name '*-Rgt*', '*RetroGameTalk*', 'Get-LinksFromHtml'
    function script:Get-Fixture {
        param([string]$Name)
        Get-DlFixture -Area rom -Name $Name -Raw
    }
    # The Repo's session is its own, so the fake goes where every new session gets its network handler.
    function script:Start-FakeRepo {
        $script:Http = New-DlFakeHandler
        Mock -ModuleName DlScripts New-DlHttpClientHandler { $script:Http }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Reset-RgtSession
    }
    function script:Add-Page {
        param([string]$Text = '', [string]$Route = '.', [int]$Status = 200, [switch]$Fault)
        $script:Http.AddRoute($Route, (New-DlFakeResponse -Text $Text -Status $Status -Fault:$Fault))
    }
    function script:Get-Uri { @($script:Http.GetRequests()).Uri }
}

Describe 'Search URL construction' {

    BeforeEach {
        Start-FakeRepo
        Add-Page (Get-Fixture 'search-results.html')
    }
    AfterEach { Reset-RgtSession }

    It 'builds a bare search against the Repo root, one GET and no sign-in' {
        Search-RetroGameTalk -Query 'Persona 3' | Out-Null
        Get-Uri | Should -BeExactly 'https://retrogametalk.com/repo/?s=Persona+3'
        $script:Http.GetRequests()[0].Method | Should -Be 'GET'
    }

    It 'url-encodes characters that would break the query string' {
        # The route matches the URI as sent (the recorded one is shown unescaped): %26 keeps the &
        # inside the query, %3A the colon.
        Start-FakeRepo
        Add-Page -Route ('(?i)' + [regex]::Escape('GET https://retrogametalk.com/repo/?s=Tom+%26+Jerry%3A+Infurnal+Escape') + '\n')
        Search-RetroGameTalk -Query "Tom & Jerry: Infurnal Escape" | Out-Null
        @(Get-Uri).Count | Should -Be 1
    }

    It 'appends the platform filter' {
        Search-RetroGameTalk -Query 'Persona 3' -PlatformSlug 'ps2-iso' | Out-Null
        Get-Uri | Should -BeExactly 'https://retrogametalk.com/repo/?s=Persona+3&platform=ps2-iso'
    }

    It 'appends region and sort filters' {
        Search-RetroGameTalk -Query 'Metal Slug' -PlatformSlug 'ps2-iso' -Region 'usa' -Sort 'downloads' | Out-Null
        Get-Uri | Should -BeExactly 'https://retrogametalk.com/repo/?s=Metal+Slug&platform=ps2-iso&region=usa&sorted=downloads'
    }

    It 'omits filters that were not asked for' {
        Search-RetroGameTalk -Query 'Zelda' -Sort 'alpha' | Out-Null
        Get-Uri | Should -BeExactly 'https://retrogametalk.com/repo/?s=Zelda&sorted=alpha'
    }

    It 'translates the four slugs whose search filter differs from their URL path' {
        # The dropdown and the permalinks disagree for these, and the wrong one returns zero
        # results rather than an error - so the mapping is load-bearing.
        $cases = [ordered]@{
            'gamecube'           = 'gcn-iso'
            'gameboy-color-roms' = 'gbc_roms'
            'gameboy-roms'       = 'gb_roms'
            'psx2psp-eboots'     = 'psx2psp'
        }
        foreach ($slug in $cases.Keys) {
            Search-RetroGameTalk -Query 'Zelda' -PlatformSlug $slug | Out-Null
            @(Get-Uri)[-1] | Should -BeExactly "https://retrogametalk.com/repo/?s=Zelda&platform=$($cases[$slug])"
        }
    }

    It 'surfaces a transport failure as a search error' {
        Start-FakeRepo
        Add-Page -Fault
        { Search-RetroGameTalk -Query 'Zelda' } | Should -Throw '*retrogametalk search request failed*injected network failure*'
    }
}

Describe 'Search result parsing' {

    BeforeAll {
        $script:Results = Get-RgtResultsFromHtml (Get-Fixture 'search-results.html')
    }

    It 'finds every game card on the page' {
        $script:Results.Count | Should -Be 9
    }

    It 'reads the real title, URL and platform off a card' {
        $first = $script:Results[0]
        $first.Title    | Should -BeExactly 'Shin Megami Tensei: Persona 3 FES'
        $first.Url      | Should -BeExactly 'https://retrogametalk.com/repo/ps2-iso/shin-megami-tensei-persona-3-fes-usa-2/'
        $first.Platform | Should -BeExactly 'ps2-iso'
    }

    It 'returns absolute Repo game URLs for every result' {
        foreach ($r in $script:Results) {
            $r.Url | Should -Match '^https://retrogametalk\.com/repo/[a-z0-9_-]+/[^/]+/$'
        }
    }

    It 'never returns the same game twice' {
        $urls = @($script:Results | ForEach-Object { $_.Url })
        ($urls | Select-Object -Unique).Count | Should -Be $urls.Count
    }

    It 'gives every result a non-empty title' {
        foreach ($r in $script:Results) { $r.Title | Should -Not -BeNullOrEmpty }
    }

    It 'decodes HTML entities in titles' {
        $html = @'
<div class="game-container"><a class="cover-link" href="https://retrogametalk.com/repo/ps2-iso/dot-hack/"></a>
<div class="game-title">.hack//G.U. Vol.1&#8212;Rebirth &amp; More</div></div>
'@
        $expected = '.hack//G.U. Vol.1' + [char]0x2014 + 'Rebirth & More'
        (Get-RgtResultsFromHtml $html)[0].Title | Should -BeExactly $expected
    }

    It 'skips navigation links that are not games' {
        $html = @'
<div class="game-container"><a class="cover-link" href="https://retrogametalk.com/repo/platforms/list/"></a>
<div class="game-title">By Platform</div></div>
<div class="game-container"><a class="cover-link" href="https://retrogametalk.com/repo/author/ingram/"></a>
<div class="game-title">Spike</div></div>
<div class="game-container"><a class="cover-link" href="https://retrogametalk.com/repo/ps2-iso/real-game/"></a>
<div class="game-title">Real Game</div></div>
'@
        $r = @(Get-RgtResultsFromHtml $html)
        $r.Count     | Should -Be 1
        $r[0].Title  | Should -BeExactly 'Real Game'
    }

    It 'returns nothing for a page with no results' {
        @(Get-RgtResultsFromHtml '<div class="games-loop"><p>Nothing found.</p></div>').Count | Should -Be 0
    }

    It 'falls back to a raw URL scan when the card markup is gone' {
        # Guards the layout-drift path: no game-container, but real game links present.
        $html = '<a href="https://retrogametalk.com/repo/n64-roms/super-mario-64/">Super Mario 64</a>'
        $r = @(Get-RgtResultsFromHtml $html)
        $r.Count        | Should -Be 1
        $r[0].Title     | Should -BeExactly 'Super Mario 64'
        $r[0].Platform  | Should -BeExactly 'n64-roms'
    }
}

Describe 'Download link reveal' {

    BeforeEach { Start-FakeRepo }
    AfterEach { Reset-RgtSession }

    It 'POSTs post_id and the WordPress nonce to the advertised endpoint' {
        Add-Page (Get-Fixture 'reveal-response.html')

        $links = @(Invoke-RgtLinkReveal -Html (Get-Fixture 'game-page.html') `
                    -GamePageUrl 'https://retrogametalk.com/repo/ps2-iso/shin-megami-tensei-persona-3-fes-usa-2/')

        $sent = $script:Http.GetRequests()[0]
        $sent.Uri    | Should -BeExactly 'https://retrogametalk.com/repo/wp-content/plugins/cdr-main/public/ajax.php'
        $sent.Method | Should -Be 'POST'
        $sent.Body   | Should -BeExactly 'post_id=6069&_wpnonce=2c3e69dc0a'
        # Without this header the endpoint answers 403.
        $sent.Headers['X-Requested-With'] | Should -BeExactly 'XMLHttpRequest'
        $sent.Headers['Referer']          | Should -BeExactly 'https://retrogametalk.com/repo/ps2-iso/shin-megami-tensei-persona-3-fes-usa-2/'
        $links.Count | Should -Be 2
    }

    It 'falls back to the known endpoint when the page does not advertise one' {
        Add-Page (Get-Fixture 'reveal-response.html')
        $html = '<div id="acf-content-wrapper" data-nonce="abc123" data-id="42"></div>'
        Invoke-RgtLinkReveal -Html $html -GamePageUrl 'https://retrogametalk.com/repo/ps2-iso/x/' | Out-Null
        Get-Uri | Should -BeExactly 'https://retrogametalk.com/repo/wp-content/plugins/cdr-main/public/ajax.php'
    }

    It 'still POSTs when the page carries no nonce' {
        Add-Page
        Invoke-RgtLinkReveal -Html '<div id="acf-content-wrapper" data-id="99"></div>' `
            -GamePageUrl 'https://retrogametalk.com/repo/ps2-iso/x/' | Out-Null
        $script:Http.GetRequests()[0].Body | Should -BeExactly 'post_id=99'
    }

    It 'returns nothing, without calling out, when there is no reveal widget' {
        @(Invoke-RgtLinkReveal -Html '<p>no widget here</p>' -GamePageUrl 'https://x/').Count | Should -Be 0
        @($script:Http.GetRequests()).Count | Should -Be 0
    }

    It 'treats a 403 from the endpoint as no links rather than an exception' {
        Add-Page -Status 403
        @(Invoke-RgtLinkReveal -Html (Get-Fixture 'game-page.html') -GamePageUrl 'https://x/').Count | Should -Be 0
        @($script:Http.GetRequests()).Count | Should -Be 1
    }

    It 'fetches the game page then reveals, end to end' {
        Add-Page (Get-Fixture 'reveal-response.html') -Route 'ajax\.php'
        Add-Page (Get-Fixture 'game-page.html')
        $links = @(Get-RgtDownloadLinks -GamePageUrl 'https://retrogametalk.com/repo/ps2-iso/persona/')
        $links.Count       | Should -Be 2
        @(Get-Uri)[0]      | Should -BeExactly 'https://retrogametalk.com/repo/ps2-iso/persona/'
        @(Get-Uri)[1]      | Should -Match 'ajax\.php$'
    }

    It 'retries once with a fresh session when the first reveal is empty' {
        # First nonce is stale; the retry's nonce is accepted.
        Add-Page -Route 'ajax\.php'
        Add-Page (Get-Fixture 'reveal-response.html') -Route 'ajax\.php'
        Add-Page (Get-Fixture 'game-page.html')
        $links = @(Get-RgtDownloadLinks -GamePageUrl 'https://retrogametalk.com/repo/ps2-iso/persona/')
        @(@(Get-Uri) -match 'ajax\.php').Count | Should -Be 2
        $links.Count     | Should -Be 2
        Should -Invoke -ModuleName DlScripts New-DlHttpClientHandler -Times 2 -Exactly
    }

    It 'gives up gracefully when the game page cannot be fetched' {
        Add-Page -Fault
        @(Get-RgtDownloadLinks -GamePageUrl 'https://retrogametalk.com/repo/ps2-iso/x/').Count | Should -Be 0
    }
}

Describe 'Download link extraction' {

    BeforeAll {
        $script:Links = @(Get-LinksFromHtml (Get-Fixture 'reveal-response.html'))
    }

    It 'pulls both files out of the reveal table' {
        $script:Links.Count | Should -Be 2
    }

    It 'reads the filename from the anchor text, not the href' {
        # The href is a download.php redirector, so the extension only exists in the text.
        $script:Links[0].Label | Should -BeExactly 'Shin Megami Tensei - Persona 3 FES (USA).7z'
        $script:Links[1].Label | Should -BeExactly 'Shin Megami Tensei - Persona 3 FES (USA)(Deinterlaced).7z'
    }

    It 'returns the real, complete download URLs' {
        $script:Links[0].Url | Should -BeExactly 'https://dl3b.retrogametalk.com/download.php?file=Shin%20Megami%20Tensei%20-%20Persona%203%20FES%20%28USA%29.7z&id=6069&platform=ps2-iso&key=2991986453'
        $script:Links[1].Url | Should -BeExactly 'https://dl3.retrogametalk.com/download.php?file=Shin%20Megami%20Tensei%20-%20Persona%203%20FES%20%28USA%29%28Deinterlaced%29.7z&id=6069&platform=ps2-iso&key=2186867636'
    }

    It 'keeps the key parameter that authorises the transfer' {
        foreach ($l in $script:Links) {
            $l.Url | Should -Match '^https://dl[0-9a-z]*\.retrogametalk\.com/download\.php\?'
            $l.Url | Should -Match '&key=\d+$'
            $l.Url | Should -Match '&id=\d+'
            $l.Url | Should -Match '&platform=[a-z0-9_-]+'
        }
    }

    It 'recognises every archive and raw-ROM extension the Repo serves' {
        foreach ($ext in @('7z', 'zip', 'rar', 'iso', 'bin', 'img', 'chd', 'pbp')) {
            $html = "<a href=""https://dl1.retrogametalk.com/download.php?file=x.$ext&key=1"">Some Game (USA).$ext</a>"
            $l = @(Get-LinksFromHtml $html)
            $l.Count    | Should -Be 1 -Because "'.$ext' should be recognised"
            $l[0].Label | Should -BeExactly "Some Game (USA).$ext"
        }
    }

    It 'decodes HTML-escaped ampersands in the href' {
        $html = '<a href="https://dl1.retrogametalk.com/download.php?file=x.7z&amp;id=1&amp;key=9">Game (USA).7z</a>'
        (Get-LinksFromHtml $html)[0].Url | Should -BeExactly 'https://dl1.retrogametalk.com/download.php?file=x.7z&id=1&key=9'
    }

    It 'falls back to hrefs that end in an archive extension' {
        $html = '<a href="https://dl1.retrogametalk.com/files/Some%20Game.zip">Download now</a>'
        $l = @(Get-LinksFromHtml $html)
        $l.Count    | Should -Be 1
        $l[0].Label | Should -BeExactly 'Download now'
    }

    It 'ignores relative and non-http hrefs' {
        @(Get-LinksFromHtml '<a href="/local/file.7z">Game.7z</a>').Count | Should -Be 0
    }

    It 'returns nothing for markup with no downloads' {
        @(Get-LinksFromHtml '<div class="download-links table"><p>No links.</p></div>').Count | Should -Be 0
    }
}


Describe 'Session handling' {

    It 'reuses one cookie jar across calls so the nonce stays valid' {
        Reset-RgtSession
        $a = Get-RgtSession
        $b = Get-RgtSession
        [object]::ReferenceEquals($a, $b) | Should -BeTrue
    }

    It 'issues a new jar after a reset' {
        Reset-RgtSession
        $a = Get-RgtSession
        Reset-RgtSession
        [object]::ReferenceEquals($a, (Get-RgtSession)) | Should -BeFalse
    }

    It 'sends a browser User-Agent' {
        Reset-RgtSession
        (Get-RgtSession).Client.DefaultRequestHeaders.UserAgent.ToString() | Should -Match '^Mozilla/5\.0'
    }
}
