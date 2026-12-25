# dl movie: a movie from YTS. The best torrent per movie goes to qBittorrent (ADR 0012: --list, --pick).

Register-DlConfigDefaults -Section 'movie' -Values @{
    quality    = '1080p'
    maxResults = 15
    ytsBaseUrl = 'https://yts.bz'
}

function Get-MovieListItem {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Candidate)

    $index = 0
    foreach ($candidate in $Candidate) {
        $index++
        $default = $index -eq 1
        [pscustomobject]@{
            index = $index; title = $candidate.Title; quality = $candidate.Quality; type = $candidate.Type
            size = $candidate.Size; seeds = $candidate.Seeds; picked = $default
            titleMatch = ($candidate.Match -gt 0); imdb = $candidate.Imdb; plot = $candidate.Plot
            label = "[$index] $($candidate.Title) | $($candidate.Label) | $($candidate.Size) | $($candidate.Seeds) seeds" + $(if ($default) { ' <- chosen without --pick' } else { '' })
        }
    }
}

function Write-MovieMismatchWarning {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Candidate, [Parameter(Mandatory)][string]$Query)

    $message = "YTS has no title matching ""$Query"". $($Candidate.Title) may be a different film"
    if ($Candidate.Plot) { $message += ": $($Candidate.Plot)" }
    if ($Candidate.Imdb) { $message += " (https://www.imdb.com/title/$($Candidate.Imdb)/)" }
    Write-DlLog -Level WARN -Message $message
}

function Invoke-DlMovie {
    <#
    .SYNOPSIS
    A movie from YTS: the best torrent to qBittorrent.
    .DESCRIPTION
    Searches YTS and takes, for each movie, the torrent of the wanted quality (a BluRay first, else
    any type; else the most seeded of any quality). Movies whose title matches best come first. The
    torrent saves into the movie library root and brings its own folder. When the movie that would be
    downloaded has no title matching the query, a warning says so with its plot and IMDb link, and
    the download still goes ahead. --list shows the numbered
    movies and downloads nothing; --pick <n> takes one.
    .PARAMETER Query
    The movie's title.
    .PARAMETER Quality
    The preferred resolution: 720p, 1080p, 2160p (or 4k), 3D. The default is movie.quality (1080p).
    .PARAMETER List
    Show the numbered movies (best first, the default marked) and download nothing.
    .PARAMETER Pick
    Download this movie from the --list numbering instead of the first.
    .PARAMETER Dest
    The library root to save into; the default is the drive registry's choice for movies.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query,
        [ValidateSet('720p', '1080p', '2160p', '4k', '3D')][string]$Quality,
        [switch]$List,
        [int]$Pick,
        [string]$Dest
    )

    $text = $Query.Trim()
    $config = Get-DlConfig -Section 'movie'
    $wanted = ConvertTo-MovieQuality -Quality $(if ($Quality) { $Quality } else { [string]$config.quality })
    $root = Resolve-DlDestination -Media movie -Override $Dest
    Write-DlLog -Level INFO -Message "Looking for $text on YTS (preferred quality $wanted)"
    $movies = @(Search-Yts -Query $text -BaseUrl ([string]$config.ytsBaseUrl))
    $candidates = @(Get-MovieCandidate -Movie $movies -Query $text -Quality $wanted -Max ([int]$config.maxResults))
    if ($candidates.Count -eq 0) {
        return (New-DlResult -Tool 'movie' -Status notFound -Title $text -Message "No movie with a torrent found for $text on YTS.")
    }
    if ($List) {
        if ($candidates[0].Match -eq 0) { Write-MovieMismatchWarning -Candidate $candidates[0] -Query $text }
        $items = @(Get-MovieListItem -Candidate $candidates)
        $message = "$($items.Count) movie(s). Download one with: dl movie ""$text"" --pick <n>"
        return (New-DlResult -Tool 'movie' -Status listed -Title $text -Message $message -Data @{ items = $items; destination = $root })
    }
    $number = 1
    if ($PSBoundParameters.ContainsKey('Pick')) {
        if ($Pick -lt 1 -or $Pick -gt $candidates.Count) {
            throw (New-DlUsageError -Message "--pick must be between 1 and $($candidates.Count) (see dl movie ""$text"" --list).")
        }
        $number = $Pick
    }
    $chosen = $candidates[$number - 1]
    if ($chosen.FellBack) {
        Write-DlLog -Level WARN -Message "No $wanted torrent for $($chosen.Title); using $($chosen.Label)"
    }
    if ($chosen.Match -eq 0) { Write-MovieMismatchWarning -Candidate $chosen -Query $text }
    $data = @{ seeds = $chosen.Seeds; size = $chosen.Size; quality = $chosen.Quality; type = $chosen.Type; titleMatch = ($chosen.Match -gt 0); imdb = $chosen.Imdb; plot = $chosen.Plot }
    return (Add-DlTorrent -Tool 'movie' -Title "$($chosen.Title) $($chosen.Label)" -Uri $chosen.Magnet -SavePath $root -Data $data)
}

Register-DlCommand -Name 'movie' -Function 'Invoke-DlMovie' -Summary 'Movies from YTS'
