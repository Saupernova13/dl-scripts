# appnetica.com: login (a form POST that sets the pb_auth cookie), the SvelteKit search data, a game
# page's download link and the .torrent file. The email and password come from the caller; which
# game to take and where it goes are the game tool's.

$script:APPNETICA_DEFAULT_BASE = 'https://appnetica.com'
$script:APPNETICA_AUTH_COOKIE = 'pb_auth'
$script:APPNETICA_FILE_LINK_PATTERNS = @(
    'href="(/file/[a-zA-Z0-9]+\?game=[a-zA-Z0-9]+)"',
    '(/file/[a-zA-Z0-9]+\?game=[a-zA-Z0-9]+)'
)

function Get-AppneticaBaseUrl {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$BaseUrl)

    if (-not $BaseUrl) {
        $BaseUrl = $script:APPNETICA_DEFAULT_BASE
    }
    return $BaseUrl.TrimEnd('/')
}

function Connect-Appnetica {
    <#
    .SYNOPSIS
    Logs in and returns the HTTP session that carries the pb_auth cookie; throws when no cookie comes back.
    .PARAMETER Email
    The account email.
    .PARAMETER Password
    The account password, as plain text (it goes into the login form and nowhere else).
    .PARAMETER BaseUrl
    The site address; defaults to https://appnetica.com.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Email,
        [Parameter(Mandatory)][string]$Password,
        [string]$BaseUrl
    )

    $base = Get-AppneticaBaseUrl -BaseUrl $BaseUrl
    $session = New-DlHttpSession
    $headers = @{ Origin = $base; Referer = "$base/" }
    try {
        Invoke-DlHttp -Uri "$base/auth?/login" -Method POST -Form @{ email = $Email; password = $Password } -Headers $headers -Session $session | Out-Null
    } catch {
        throw "Appnetica login failed: $($_.Exception.Message)"
    }
    $cookie = @($session.Cookies.GetCookies([uri]$base) | Where-Object { $_.Name -eq $script:APPNETICA_AUTH_COOKIE })
    if ($cookie.Count -eq 0) {
        throw 'Appnetica login failed: no pb_auth cookie came back. Check the stored login (dl credential set appnetica).'
    }
    return $session
}

function Get-AppneticaValue {
    # SvelteKit's data array stores repeated values once and points at them by index. JSON whole
    # numbers are [int] in Windows PowerShell 5.1 and [long] in PowerShell 7.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Data,
        $Value
    )

    if ($Value -is [int] -or $Value -is [long]) {
        return $Data[$Value]
    }
    return $Value
}

function Get-AppneticaProperty {
    [CmdletBinding()]
    param($Object, [Parameter(Mandatory)][string]$Name)

    if ($null -eq $Object -or -not $Object.PSObject.Properties[$Name]) {
        return $null
    }
    return $Object.$Name
}

function ConvertFrom-AppneticaSearchJson {
    <#
    .SYNOPSIS
    Parses the search page's SvelteKit data into games: Title, Slug, Url and PublicationType (steam_folder, dec, gog...), in the site's order.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Json,
        [string]$BaseUrl
    )

    $base = Get-AppneticaBaseUrl -BaseUrl $BaseUrl
    $page = $Json | ConvertFrom-Json
    $node = $null
    foreach ($candidate in $page.nodes) {
        $uses = Get-AppneticaProperty -Object $candidate -Name 'uses'
        if ($candidate.type -eq 'data' -and $uses -and (Get-AppneticaProperty -Object $uses -Name 'search_params')) {
            $node = $candidate
            break
        }
    }
    if (-not $node) {
        throw 'The appnetica search answer has no results node; the site may have changed.'
    }
    $data = @($node.data)
    $games = Get-AppneticaValue -Data $data -Value (Get-AppneticaProperty -Object $data[0] -Name 'games')
    $items = Get-AppneticaValue -Data $data -Value (Get-AppneticaProperty -Object $games -Name 'items')
    $rows = foreach ($ref in $items) {
        $game = Get-AppneticaValue -Data $data -Value $ref
        $title = Get-AppneticaValue -Data $data -Value (Get-AppneticaProperty -Object $game -Name 'title')
        $slug = Get-AppneticaValue -Data $data -Value (Get-AppneticaProperty -Object $game -Name 'slug')
        $expand = Get-AppneticaValue -Data $data -Value (Get-AppneticaProperty -Object $game -Name 'expand')
        $type = Get-AppneticaValue -Data $data -Value (Get-AppneticaProperty -Object $expand -Name 'publication_type')
        $source = Get-AppneticaValue -Data $data -Value (Get-AppneticaProperty -Object $type -Name 'source')
        [pscustomobject]@{ Title = [string]$title; Slug = [string]$slug; Url = "$base/games/$slug"; PublicationType = [string]$source }
    }
    return @($rows)
}

function Search-Appnetica {
    <#
    .SYNOPSIS
    Searches appnetica for a title and returns its games (see ConvertFrom-AppneticaSearchJson).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$Query,
        [string]$BaseUrl
    )

    $base = Get-AppneticaBaseUrl -BaseUrl $BaseUrl
    $uri = "$base/search/__data.json?term=$([System.Net.WebUtility]::UrlEncode($Query))&x-sveltekit-invalidated=011"
    return @(ConvertFrom-AppneticaSearchJson -Json (Invoke-DlHttp -Uri $uri -Session $Session) -BaseUrl $base)
}

function ConvertFrom-AppneticaGameHtml {
    <#
    .SYNOPSIS
    Finds the .torrent link (/file/<id>?game=<id>) on a game page and returns its absolute URL, or $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [string]$BaseUrl
    )

    $base = Get-AppneticaBaseUrl -BaseUrl $BaseUrl
    foreach ($pattern in $script:APPNETICA_FILE_LINK_PATTERNS) {
        $match = [regex]::Match($Html, $pattern)
        if ($match.Success) {
            return $base + $match.Groups[$match.Groups.Count - 1].Value
        }
    }
    return $null
}

function Get-AppneticaDownloadUrl {
    <#
    .SYNOPSIS
    Reads a game page and returns the absolute URL of its .torrent file, or $null when the page has no link.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$GameUrl,
        [string]$BaseUrl
    )

    return (ConvertFrom-AppneticaGameHtml -Html (Invoke-DlHttp -Uri $GameUrl -Session $Session) -BaseUrl $BaseUrl)
}

function Get-AppneticaTorrent {
    <#
    .SYNOPSIS
    Downloads a .torrent file and returns its bytes.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$Url
    )

    $bytes = Invoke-DlHttp -Uri $Url -Session $Session -As Bytes
    return , $bytes
}
