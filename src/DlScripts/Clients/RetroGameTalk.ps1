# RetroGameTalk's ROM repository ("The Repo", https://retrogametalk.com/repo/): platform tables,
# search, and per-game link discovery. Which result and which link to take is the rom tool's.
#
# The Repo is a WordPress catalogue under a XenForo forum. Two things follow:
#
#   * There is no sign-in step. The members-only gate is browser-side JavaScript, which a
#     script never executes, so every request below is unauthenticated. The one cookie jar
#     exists only to keep a WordPress nonce and the PHPSESSID that minted it consistent.
#   * The download table is not in the page. "Show Links" POSTs the post id plus a per-page
#     nonce to the cdr-main ajax endpoint, which returns the table as an HTML fragment.
#
# The resolved dl*.retrogametalk.com URLs carry their own authorisation in the ?key=, which is
# what lets a plain download fetch them cookieless.

$script:RGT_REPO_URL = 'https://retrogametalk.com/repo'
$script:RGT_ACCEPT = 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8'
$script:RGT_TIMEOUT_SEC = 45

# Extensions The Repo can serve - archives plus raw disc images. Drives the link regex.
$script:RGT_LINK_EXTENSIONS_RX = ('7z', 'zip', 'rar', 'iso', 'bin', 'img', 'chd', 'pbp') -join '|'

# Platform alias -> Repo category slug, used in the search URL and game page paths.
# There is no 3DS entry: The Repo does not carry 3DS games.
$script:RGT_PLATFORM_SLUGS = @{
    "ps2"          = "ps2-iso"
    "ps1"          = "psx-iso"
    "psx"          = "psx-iso"
    "psp"          = "psp"
    "eboot"        = "psx2psp-eboots"
    "vita"         = "vita"
    "n64"          = "n64-roms"
    "gamecube"     = "gamecube"
    "gc"           = "gamecube"
    "wii"          = "wii-iso"
    "nds"          = "nds-roms"
    "ds"           = "nds-roms"
    "gba"          = "gba-roms"
    "snes"         = "snes-rom"
    "nes"          = "nes-roms"
    "fds"          = "famicom_disk_system"
    "gbc"          = "gameboy-color-roms"
    "gb"           = "gameboy-roms"
    "dreamcast"    = "dc-iso"
    "dc"           = "dc-iso"
    "saturn"       = "sega_saturn_isos"
    "segacd"       = "sega_cd_isos"
    "genesis"      = "sega_genesis_roms"
    "megadrive"    = "sega_genesis_roms"
    "32x"          = "sega_32x_roms"
    "sms"          = "sms_roms"
    "mastersystem" = "sms_roms"
    "gamegear"     = "game-gear"
    "gg"           = "game-gear"
    "pico"         = "sega-pico"
    "3do"          = "3do-iso"
    "amiga"        = "amiga"
    "arcade"       = "arcade"
    "msx"          = "msx-roms"
    "msdos"        = "msdos"
    "dos"          = "msdos"
    "windows"      = "windows"
    "scummvm"      = "scummvm"
    "neogeocd"     = "neo-geo-cd"
    "ngp"          = "neo-geo-pocket"
    "ngpc"         = "neo-geo-pocket"
    "pc88"         = "pc-88"
    "pc98"         = "pc-98"
    "pcfx"         = "pc-fx"
    "tg16"         = "turbografx-16"
    "pcengine"     = "turbografx-16"
    "tgcd"         = "turbografx-cd"
    "wonderswan"   = "wonderswan"
    "ws"           = "wonderswan"
}

# Category slug -> value the search form's `platform=` filter expects.
#
# Usually the same string, but not always. Passing the category slug for one of the odd ones
# returns ZERO results rather than an error, so every slug that disagrees must be listed here.
# Source of truth is <select id="platform"> on /repo/?s=<anything>.
$script:RGT_PLATFORM_SEARCH_VALUES = @{
    "gamecube"            = "gcn-iso"
    "gameboy-color-roms"  = "gbc_roms"
    "gameboy-roms"        = "gb_roms"
    "psx2psp-eboots"      = "psx2psp"
}


# Repo paths that are site furniture, not game categories - skipped when scanning hrefs.
$script:RGT_NON_GAME_SLUGS = @('page', 'category', 'tag', 'author', 'guides', 'news', 'reviews',
    'platforms', 'recent-comments', 'contact', 'dmca', 'privacy-policy', 'user-agreement',
    'sitemap', 'bios-files', 'wp-content', 'wp-admin', 'wp-includes', 'cdn-cgi')

# --- Session ------------------------------------------------------------------
#
# One cookie jar for the whole run, and not for a login - there isn't one. WordPress ties the
# reveal nonce to the PHPSESSID it was minted under, so one session keeps the two consistent.

$script:RGT_SESSION = $null

function Get-RgtSession {
    [CmdletBinding()]
    param()

    if (-not $script:RGT_SESSION) {
        $script:RGT_SESSION = New-DlHttpSession
    }
    return $script:RGT_SESSION
}

function Reset-RgtSession {
    # Drops the cookie jar so the next request starts a fresh PHPSESSID. A rejected reveal is the
    # symptom of a nonce whose session the server has already expired.
    [CmdletBinding()]
    param()

    $script:RGT_SESSION = $null
}

function Get-RgtPlatformSlug {
    <#
    .SYNOPSIS
    The Repo category slug for a platform alias (ps2, psx, gc ...), or '' when The Repo has no such platform.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Alias)

    $key = $Alias.Trim().ToLowerInvariant()
    if ($script:RGT_PLATFORM_SLUGS.ContainsKey($key)) {
        return [string]$script:RGT_PLATFORM_SLUGS[$key]
    }
    return ''
}

function Invoke-RgtWeb {
    # One request in the shared session; returns the response text.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        [string]$Body,
        [hashtable]$ExtraHeaders,
        [string]$Referer
    )

    $headers = @{ 'Accept' = $script:RGT_ACCEPT; 'Accept-Language' = 'en-US,en;q=0.5' }
    if ($Referer) { $headers['Referer'] = $Referer }
    if ($ExtraHeaders) { foreach ($name in $ExtraHeaders.Keys) { $headers[$name] = $ExtraHeaders[$name] } }
    $arguments = @{ Uri = $Uri; Method = $Method; Headers = $headers; Session = (Get-RgtSession); TimeoutSec = $script:RGT_TIMEOUT_SEC }
    if ($Method -eq 'POST') {
        $arguments.Body = $Body
        $arguments.ContentType = 'application/x-www-form-urlencoded'
    }
    return [string](Invoke-DlHttp @arguments)
}

# --- Search -------------------------------------------------------------------

function Get-LinksFromHtml {
    param([string]$Html)
    $links = @()
    $archExts = $script:RGT_LINK_EXTENSIONS_RX

    # Primary: anchor text is the filename. The href is a download.php?file=... redirector,
    # so only the text carries the name.
    $pattern = '<a[\s\S]+?href="([^"]+)"[^>]*>\s*([^<]+\.' + '(' + $archExts + '))\s*</a>'
    $found = [regex]::Matches($Html, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    foreach ($m in $found) {
        $url   = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value.Trim())
        $label = [System.Net.WebUtility]::HtmlDecode($m.Groups[2].Value.Trim())
        if ($url -match '^https?://') {
            $links += [PSCustomObject]@{ Label = $label; Url = $url }
        }
    }
    if ($links.Count -gt 0) { return $links }

    # Fallback: href itself ends with an archive extension
    $pattern2 = '<a[\s\S]+?href="([^"]+\.' + '(' + $archExts + ')(?:\?[^"]*)?)"[^>]*>([^<]*)</a>'
    $found2 = [regex]::Matches($Html, $pattern2, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    foreach ($m in $found2) {
        $url   = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value.Trim())
        $label = [System.Net.WebUtility]::HtmlDecode($m.Groups[3].Value.Trim())
        if (-not $label) { $label = [System.IO.Path]::GetFileName(($url -split '\?')[0]) }
        if ($url -match '^https?://') {
            $links += [PSCustomObject]@{ Label = $label; Url = $url }
        }
    }
    return $links
}

function Search-RetroGameTalk {
    <#
    .SYNOPSIS
    Searches The Repo and returns its result cards as Title, Url and Platform (the category slug); a transport failure throws "retrogametalk search request failed".
    .PARAMETER Query
    The words to search for.
    .PARAMETER PlatformSlug
    A Repo category slug; the search filter's own value is looked up for the few slugs where it differs.
    .PARAMETER Region
    Region filter (usa, europe, japan ...), or empty.
    .PARAMETER Sort
    Sort order (downloads, alpha ...), or empty.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [string]$PlatformSlug = '',
        [string]$Region = '',
        [string]$Sort = ''
    )

    $url = "$script:RGT_REPO_URL/?s=$([System.Net.WebUtility]::UrlEncode($Query))"
    if ($PlatformSlug) {
        # The filter wants the dropdown's value, which is not always the category slug.
        $filterValue = if ($script:RGT_PLATFORM_SEARCH_VALUES.ContainsKey($PlatformSlug)) { $script:RGT_PLATFORM_SEARCH_VALUES[$PlatformSlug] } else { $PlatformSlug }
        if ($filterValue -ne $PlatformSlug) {
            Write-DlLog -Level DEBUG -Message "Search filter for '$PlatformSlug' is '$filterValue'."
        }
        $url += "&platform=$filterValue"
    }
    if ($Region) { $url += "&region=$([System.Net.WebUtility]::UrlEncode($Region))" }
    if ($Sort) { $url += "&sorted=$([System.Net.WebUtility]::UrlEncode($Sort))" }
    Write-DlLog -Level DEBUG -Message "Searching: $url"
    try {
        $html = Invoke-RgtWeb -Uri $url -Referer "$script:RGT_REPO_URL/"
    } catch {
        # Re-thrown so the tool can classify the cause and decide whether to try another source.
        throw "retrogametalk search request failed: $($_.Exception.Message)"
    }
    return @(Get-RgtResultsFromHtml -Html $html)
}


# Parse a Repo listing (search results, platform index) into title/url/platform rows.
#
# One <div class="game-container"> per game, holding a .cover-link anchor and a .game-title
# div. Splitting on the container keeps the two associated even when a card grows extra
# markup between them, which a single flat regex could not promise.
function Get-RgtResultsFromHtml {
    param([string]$Html)

    $results = @()
    $seen    = @{}
    $gameUrlPat = 'https://retrogametalk\.com/repo/([a-z0-9_-]+)/([^/"]+)/'

    $blocks = [regex]::Split($Html, '(?=<div class="game-container">)')
    foreach ($block in $blocks) {
        if ($block -notmatch 'class="cover-link"') { continue }

        $linkMatch = [regex]::Match($block, 'class="cover-link"[^>]*href="(' + $gameUrlPat + ')"')
        if (-not $linkMatch.Success) {
            $linkMatch = [regex]::Match($block, 'href="(' + $gameUrlPat + ')"[^>]*class="cover-link"')
        }
        if (-not $linkMatch.Success) { continue }

        $gameUrl  = $linkMatch.Groups[1].Value.Trim()
        $platSlug = $linkMatch.Groups[2].Value.Trim()
        if ($platSlug -in $script:RGT_NON_GAME_SLUGS) { continue }
        if ($gameUrl -match '/page/')          { continue }
        if ($seen.ContainsKey($gameUrl))       { continue }

        $titleMatch = [regex]::Match($block, 'class="game-title"[^>]*>([^<]+)<')
        $title = if ($titleMatch.Success) {
            [System.Net.WebUtility]::HtmlDecode(($titleMatch.Groups[1].Value -replace '\s+', ' ').Trim())
        } else {
            # No title div (layout drift): fall back to the slug so the result is still usable.
            (Get-Culture).TextInfo.ToTitleCase(($linkMatch.Groups[3].Value -replace '-', ' '))
        }
        if (-not $title) { continue }

        $seen[$gameUrl] = $true
        $results += [PSCustomObject]@{ Title = $title; Url = $gameUrl; Platform = $platSlug }
    }

    if ($results.Count -gt 0) { return $results }

    # Fallback: no game-container markup at all - scan every Repo game URL on the page.
    Write-DlLog -Level DEBUG -Message "Game-container parsing found nothing; falling back to a raw URL scan."
    $urlMatches = [regex]::Matches($Html, 'href="(' + $gameUrlPat + ')"[^>]*>([^<]*)</a>')
    foreach ($m in $urlMatches) {
        $gameUrl  = $m.Groups[1].Value.Trim()
        $platSlug = $m.Groups[2].Value.Trim()
        $title    = [System.Net.WebUtility]::HtmlDecode(($m.Groups[4].Value -replace '\s+', ' ').Trim())
        if (-not $title) { continue }
        if ($platSlug -in $script:RGT_NON_GAME_SLUGS) { continue }
        if ($gameUrl -match '/page/')          { continue }
        if ($seen.ContainsKey($gameUrl))       { continue }
        $seen[$gameUrl] = $true
        $results += [PSCustomObject]@{ Title = $title; Url = $gameUrl; Platform = $platSlug }
    }
    return $results
}

# --- Link discovery -----------------------------------------------------------

function Get-RgtDownloadLinks {
    <#
    .SYNOPSIS
    Opens a game page and digs out its download links as Label and Url.
    .DESCRIPTION
    "Show Links" POSTs { post_id, _wpnonce } to the cdr-main ajax endpoint with
    X-Requested-With: XMLHttpRequest and gets the table back as an HTML fragment. All three
    inputs are per-page and scraped fresh every time; the nonce is short-lived. An empty reveal
    is retried once with a fresh session, then the page itself is scanned for inline links.
    .PARAMETER GamePageUrl
    The game's page on The Repo (a Url from Search-RetroGameTalk).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$GamePageUrl)

    Write-DlLog -Level DEBUG -Message 'Fetching game page...'
    try {
        $html = Invoke-RgtWeb -Uri $GamePageUrl -Referer "$script:RGT_REPO_URL/"
    } catch {
        Write-DlLog -Level ERROR -Message "Failed to fetch game page: $($_.Exception.Message)"
        return @()
    }
    $links = @(Invoke-RgtLinkReveal -Html $html -GamePageUrl $GamePageUrl)
    if ($links.Count -gt 0) {
        return $links
    }
    # An expired session shows up here: the page renders, but its nonce was minted under a
    # PHPSESSID the server has dropped. Start a fresh session and retry once.
    Write-DlLog -Level DEBUG -Message 'Link reveal came back empty; retrying once with a fresh session.'
    Reset-RgtSession
    try {
        $retryHtml = Invoke-RgtWeb -Uri $GamePageUrl -Referer "$script:RGT_REPO_URL/"
        $links = @(Invoke-RgtLinkReveal -Html $retryHtml -GamePageUrl $GamePageUrl)
        if ($links.Count -gt 0) {
            return $links
        }
        $html = $retryHtml
    } catch {
        Write-DlLog -Level DEBUG -Message "Retry with a fresh session failed: $($_.Exception.Message)"
    }
    # Last resort: the links are occasionally inlined on the page itself (older posts).
    Write-DlLog -Level DEBUG -Message 'Falling back to a raw href scan on the game page.'
    return @(Get-LinksFromHtml -Html $html)
}

function Invoke-RgtLinkReveal {
    # One reveal attempt against an already-fetched game page.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$GamePageUrl
    )

    $wrapper = [regex]::Match($Html, '<div\s+id="acf-content-wrapper"[^>]*>')
    if (-not $wrapper.Success) {
        $wrapper = [regex]::Match($Html, '<div[^>]*id="acf-content-wrapper"[^>]*>')
    }
    if (-not $wrapper.Success) {
        Write-DlLog -Level DEBUG -Message 'No acf-content-wrapper on the page - nothing to reveal.'
        return @()
    }
    $postId = [regex]::Match($wrapper.Value, 'data-id="([^"]+)"').Groups[1].Value
    $nonce = [regex]::Match($wrapper.Value, 'data-nonce="([^"]+)"').Groups[1].Value
    if (-not $postId) {
        Write-DlLog -Level DEBUG -Message 'acf-content-wrapper carries no data-id.'
        return @()
    }
    # The endpoint is advertised in-page; only fall back to the known path if it is absent.
    $ajaxUrl = [regex]::Match($Html, 'var cdrData\s*=\s*\{"ajaxUrl":"([^"]+)"').Groups[1].Value -replace '\\/', '/'
    if (-not $ajaxUrl) {
        $ajaxUrl = "$script:RGT_REPO_URL/wp-content/plugins/cdr-main/public/ajax.php"
    }
    Write-DlLog -Level DEBUG -Message "Revealing links: post_id=$postId nonce=$(if ($nonce) { 'yes' } else { 'MISSING' })"
    $body = "post_id=$([System.Net.WebUtility]::UrlEncode($postId))"
    if ($nonce) {
        $body += "&_wpnonce=$([System.Net.WebUtility]::UrlEncode($nonce))"
    }
    try {
        $fragment = Invoke-RgtWeb -Uri $ajaxUrl -Method POST -Body $body -Referer $GamePageUrl -ExtraHeaders @{ 'X-Requested-With' = 'XMLHttpRequest' }
    } catch {
        # 403 here means the nonce was rejected (expired, or minted for another session).
        Write-DlLog -Level DEBUG -Message "Link reveal POST failed: $($_.Exception.Message)"
        return @()
    }
    $links = @(Get-LinksFromHtml -Html $fragment)
    Write-DlLog -Level DEBUG -Message "Reveal returned $($fragment.Length) bytes, $($links.Count) link(s)."
    return $links
}
