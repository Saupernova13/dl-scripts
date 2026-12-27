# The Pirate Bay through its apibay.org JSON API: search rows and the magnet link for one. Safety
# filtering, scoring and which row to take are the calling tool's.

$script:PIRATEBAY_API = 'https://apibay.org/q.php'
$script:PIRATEBAY_TV_CATEGORY = 200
$script:PIRATEBAY_TRACKERS = @(
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://open.tracker.cl:1337/announce',
    'udp://tracker.openbittorrent.com:6969/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://open.stealth.si:80/announce'
)

function New-PirateBayMagnet {
    <#
    .SYNOPSIS
    Builds the magnet link for a torrent: its info hash, its URL-encoded name and the public trackers.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$InfoHash,
        [Parameter(Mandatory)][string]$Name
    )

    $trackers = ($script:PIRATEBAY_TRACKERS | ForEach-Object { '&tr=' + [System.Net.WebUtility]::UrlEncode($_) }) -join ''
    return "magnet:?xt=urn:btih:$InfoHash&dn=$([System.Net.WebUtility]::UrlEncode($Name))$trackers"
}

function ConvertFrom-PirateBayJson {
    <#
    .SYNOPSIS
    Parses an apibay answer into rows: Id, Name, InfoHash, Seeders, Leechers, SizeBytes, Magnet. An empty answer or the "no results" row gives nothing.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Json = '')

    if (-not $Json.Trim()) {
        return @()
    }
    # foreach, not @(): Windows PowerShell hands a parsed JSON array down as one object.
    $items = @()
    foreach ($item in ($Json | ConvertFrom-Json)) {
        $items += $item
    }
    if ($items.Count -eq 1 -and [string]$items[0].id -eq '0') {
        return @()
    }
    $rows = @(foreach ($item in $items) {
        if (-not $item.name -or -not $item.info_hash) {
            continue
        }
        [pscustomobject]@{
            Id        = [string]$item.id
            Name      = [string]$item.name
            InfoHash  = [string]$item.info_hash
            Seeders   = [int]$item.seeders
            Leechers  = [int]$item.leechers
            SizeBytes = [long]$item.size
            Magnet    = New-PirateBayMagnet -InfoHash ([string]$item.info_hash) -Name ([string]$item.name)
        }
    })
    return @($rows)
}

function Search-PirateBay {
    <#
    .SYNOPSIS
    Searches the TV category (200) and returns the rows in the API's order.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Query)

    # An apostrophe in the search gives no results at all.
    $text = $Query -replace "['\u2019``]", ''
    $uri = "${script:PIRATEBAY_API}?q=$([System.Net.WebUtility]::UrlEncode($text))&cat=$script:PIRATEBAY_TV_CATEGORY"
    return @(ConvertFrom-PirateBayJson -Json (Invoke-DlHttp -Uri $uri))
}
