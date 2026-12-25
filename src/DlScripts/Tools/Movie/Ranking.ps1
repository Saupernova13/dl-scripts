# What the movie tool makes of YTS movies: the quality names, the torrent chosen for a movie, and
# the candidate list in a deterministic order (ADR 0012).

function ConvertTo-MovieQuality {
    # YTS's labels: "4k"/"uhd" is 2160p, "720" is 720p, "3d" is 3D; anything else is lowercased and kept.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Quality = '')

    $text = $Quality.Trim().ToLowerInvariant()
    if ($text -in @('4k', 'uhd')) { return '2160p' }
    if ($text -match '^\d+$') { return "${text}p" }
    if ($text -eq '3d') { return '3D' }
    return $text
}

function Select-MovieTorrent {
    <#
    .SYNOPSIS
    Picks a movie's torrent: the most seeded BluRay of the quality, else the most seeded of the quality, else the most seeded of any quality (-FellBack).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Torrent,
        [Parameter(Mandatory)][string]$Quality
    )

    $tiers = @(
        @($Torrent | Where-Object { $_.Quality -eq $Quality -and $_.Type -match 'blu.?ray' }),
        @($Torrent | Where-Object { $_.Quality -eq $Quality }),
        @($Torrent)
    )
    for ($i = 0; $i -lt $tiers.Count; $i++) {
        if ($tiers[$i].Count -gt 0) {
            $best = $tiers[$i] | Sort-Object -Property @{ Expression = 'Seeds'; Descending = $true } | Select-Object -First 1
            return [pscustomobject]@{ Torrent = $best; FellBack = ($i -eq 2) }
        }
    }
}

function Get-MovieTitleMatch {
    # 2 when the title is the query, 1 when it contains it, else 0 (punctuation ignored, and the movie's own year when it ends the query after other words).
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Query,
        [int]$Year
    )

    $key = ConvertTo-DlMatchKey -Text $Title
    $wanted = ConvertTo-DlMatchKey -Text $Query
    if ($Year -and $wanted -like "* $Year") { $wanted = $wanted.Substring(0, $wanted.Length - "$Year".Length).TrimEnd() }
    if (-not $wanted) { return 0 }
    if ($key -eq $wanted) { return 2 }
    if (" $key " -like "* $wanted *") { return 1 }
    return 0
}

function Get-MovieCandidate {
    <#
    .SYNOPSIS
    One candidate per movie (its chosen torrent), best first: title match, then having the asked quality, then seeds; ties keep the API's order so --pick numbers stay stable. Returns the first -Max.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Movie,
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][string]$Quality,
        [Parameter(Mandatory)][int]$Max
    )

    $order = 0
    $candidates = @(foreach ($movie in $Movie) {
        $order++
        $choice = Select-MovieTorrent -Torrent @($movie.Torrents) -Quality $Quality
        $torrent = $choice.Torrent
        $label = if ($torrent.Type -match 'blu.?ray') { "$($torrent.Quality) BluRay" } else { "$($torrent.Quality) $($torrent.Type)" }
        [pscustomobject]@{
            Order    = $order
            Title    = "$($movie.Title) ($($movie.Year))"
            Quality  = $torrent.Quality
            Type     = $torrent.Type
            Label    = $label
            Size     = $torrent.Size
            Seeds    = $torrent.Seeds
            Magnet   = $torrent.Magnet
            Match    = Get-MovieTitleMatch -Title $movie.Title -Query $Query -Year $movie.Year
            Imdb     = $movie.Imdb
            Plot     = $movie.Plot
            FellBack = $choice.FellBack
        }
    })
    return @($candidates | Sort-Object -Property @{ Expression = 'Match'; Descending = $true }, @{ Expression = 'FellBack' }, @{ Expression = 'Seeds'; Descending = $true }, @{ Expression = 'Order' } |
            Select-Object -First $Max)
}
