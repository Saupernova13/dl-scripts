# Choosing a KissKH drama for a title, and when the tv tool consults KissKH at all.

function ConvertTo-TvTitleKey {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Title = '')

    if (-not $Title) {
        return ''
    }
    return (ConvertTo-DlMatchKey -Text $Title -DropYear)
}

function Get-TvKissKHMatch {
    <#
    .SYNOPSIS
    Returns the search results that match the query, best first.
    .DESCRIPTION
    Strict means an exact normalised title only (case, punctuation and a trailing "(YYYY)" ignored).
    Otherwise results rank exact, then title starts with the query on a word boundary, then every
    query word present as a word in the title; nothing else counts. Ties keep the API's order.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [AllowEmptyCollection()][object[]]$Result = @(),
        [switch]$Strict
    )

    $key = ConvertTo-TvTitleKey -Title $Query
    if (-not $key) {
        return @()
    }
    $words = @($key -split ' ')
    $ranked = @()
    $order = 0
    foreach ($item in @($Result)) {
        $order++
        if (-not $item -or -not $item.title) {
            continue
        }
        $title = ConvertTo-TvTitleKey -Title ([string]$item.title)
        $rank = 0
        if ($title -eq $key) {
            $rank = 3
        } elseif (-not $Strict) {
            if ($title.StartsWith("$key ")) {
                $rank = 2
            } else {
                $titleWords = @($title -split ' ')
                if (@($words | Where-Object { $titleWords -notcontains $_ }).Count -eq 0) {
                    $rank = 1
                }
            }
        }
        if ($rank -gt 0) {
            $ranked += [pscustomobject]@{ Rank = $rank; Order = $order; Item = $item }
        }
    }
    return @($ranked | Sort-Object -Property @{ Expression = 'Rank'; Descending = $true }, @{ Expression = 'Order' } |
            ForEach-Object { $_.Item })
}

function Test-TvKissKHFallback {
    <#
    .SYNOPSIS
    Returns why the tool should try KissKH instead of the torrent it found, or $null to stay with the torrent.
    .DESCRIPTION
    -Torrent is the ranked list, best first: no usable torrent, or a best one under -MinSeeders.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Torrent = @(),
        [int]$MinSeeders = 5
    )

    $list = @($Torrent)
    if ($list.Count -eq 0) {
        return 'TPB has no usable torrents'
    }
    if ([int]$list[0].Seeders -lt $MinSeeders) {
        return "TPB best has $($list[0].Seeders) seeds (< $MinSeeders)"
    }
    return $null
}

function ConvertTo-TvShowKey {
    # Torrent names drop apostrophes and spell out "&": "Grey's Anatomy" is "Greys Anatomy", "Law & Order" is "Law and Order".
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)

    return (ConvertTo-DlMatchKey -Text ($Name -replace "['\u2019``]", '' -replace '&', ' and ') -DropYear)
}

function Get-TvTitleMatch {
    <#
    .SYNOPSIS
    2 when the torrent is the same show as the query, 1 when its show name contains the query's words as a phrase, else 0.
    .DESCRIPTION
    The query goes through Get-TvShowName too, so "Cold Case season 2" and "Cold Case 2003" read as "Cold Case".
    Case, punctuation and a trailing country word (The Office US) are ignored. Two different years cap the result at 1.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$TorrentName,
        [Parameter(Mandatory)][string]$Query
    )

    $show = Get-TvShowName -TorrentName $TorrentName
    $wanted = Get-TvShowName -TorrentName $Query
    if (-not $wanted) {
        $wanted = $Query
    }
    $wantedKey = ConvertTo-TvShowKey -Name $wanted
    if (-not $show -or -not $wantedKey) {
        return 0
    }
    $key = ConvertTo-TvShowKey -Name $show
    if ($key -match ' (us|uk|au|nz|ca)$' -and -not $wantedKey.EndsWith(" $($Matches[1])")) {
        $key = $key.Substring(0, $key.Length - 3)
    }
    $result = 0
    if ($key -eq $wantedKey) {
        $result = 2
    } elseif (" $key " -like "* $wantedKey *") {
        $result = 1
    }
    $years = @(foreach ($text in @($show, $wanted)) { if ($text -match '\(((?:19|20)\d{2})\)$') { $Matches[1] } })
    if ($years.Count -eq 2 -and $years[0] -ne $years[1]) {
        return [Math]::Min($result, 1)
    }
    return $result
}
