# YTS through its list_movies JSON API: movies with their torrents and a magnet link for each. Which
# torrent to take is the movie tool's. The host moves now and then, so the caller passes the base URL.

$script:YTS_DEFAULT_BASE = 'https://yts.bz'
$script:YTS_SEARCH_LIMIT = 50
$script:YTS_TRACKERS = @(
    'udp://open.demonii.com:1337/announce',
    'udp://tracker.openbittorrent.com:80',
    'udp://tracker.coppersurfer.tk:6969',
    'udp://glotorrents.pw:6969/announce',
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://torrent.gresille.org:80/announce',
    'udp://p4p.arenabg.com:1337',
    'udp://tracker.leechers-paradise.org:6969'
)

function Get-YtsBaseUrl {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$BaseUrl)

    if (-not $BaseUrl) {
        $BaseUrl = $script:YTS_DEFAULT_BASE
    }
    return $BaseUrl.TrimEnd('/')
}

function New-YtsMagnet {
    <#
    .SYNOPSIS
    Builds the magnet link for a torrent: its info hash, its URL-encoded name and the public trackers.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Hash,
        [Parameter(Mandatory)][string]$Name
    )

    $trackers = ($script:YTS_TRACKERS | ForEach-Object { '&tr=' + [System.Net.WebUtility]::UrlEncode($_) }) -join ''
    return "magnet:?xt=urn:btih:$Hash&dn=$([System.Net.WebUtility]::UrlEncode($Name))$trackers"
}

function ConvertFrom-YtsJson {
    <#
    .SYNOPSIS
    Parses a list_movies answer into movies: Title, Year, Rating, Imdb (the IMDb id), Plot, Torrents (Quality, Type, Size, SizeBytes, Seeds, Peers, Hash, Url, Magnet). Movies without torrents are left out; an API status other than ok throws.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)

    $answer = $Json | ConvertFrom-Json
    if ([string]$answer.status -ne 'ok') {
        throw "YTS answered: $($answer.status_message)"
    }
    if (-not $answer.data.PSObject.Properties['movies']) {
        return @()
    }
    $movies = @(foreach ($movie in $answer.data.movies) {
        $title = [string]$movie.title
        $year = [int]$movie.year
        $torrents = @(foreach ($torrent in $movie.torrents) {
            $label = if ([string]$torrent.type -match 'blu.?ray') { 'BluRay' } else { [string]$torrent.type }
            [pscustomobject]@{
                Quality   = [string]$torrent.quality
                Type      = [string]$torrent.type
                Size      = [string]$torrent.size
                SizeBytes = [long]$torrent.size_bytes
                Seeds     = [int]$torrent.seeds
                Peers     = [int]$torrent.peers
                Hash      = [string]$torrent.hash
                Url       = [string]$torrent.url
                Magnet    = New-YtsMagnet -Hash ([string]$torrent.hash) -Name "$title ($year) [$($torrent.quality) $label] [YTS]"
            }
        })
        if ($torrents.Count -eq 0) {
            continue
        }
        $imdb = if ($movie.PSObject.Properties['imdb_code']) { [string]$movie.imdb_code } else { '' }
        $plot = if ($movie.PSObject.Properties['summary']) { [string]$movie.summary } else { '' }
        [pscustomobject]@{ Title = $title; Year = $year; Rating = [double]$movie.rating; Imdb = $imdb; Plot = $plot; Torrents = $torrents }
    })
    return @($movies)
}

function Search-Yts {
    <#
    .SYNOPSIS
    Searches YTS for a title and returns its movies, most seeded first, as ConvertFrom-YtsJson shapes them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [string]$BaseUrl
    )

    $uri = "$(Get-YtsBaseUrl -BaseUrl $BaseUrl)/api/v2/list_movies.json?query_term=$([System.Net.WebUtility]::UrlEncode($Query))&sort_by=seeds&limit=$script:YTS_SEARCH_LIMIT"
    return @(ConvertFrom-YtsJson -Json (Invoke-DlHttp -Uri $uri))
}
