# dl anime: an anime series or film from nyaa.si. The best-scored torrent goes to qBittorrent (ADR 0012: --list, --pick).

Register-DlConfigDefaults -Section 'anime' -Values @{
    maxResults          = 75
    autoAppendDualAudio = $true
    preferredUploaders  = @('judas', 'cerebrus', 'cleo', 'animetime')
}

$script:ANIME_NYAA_CATEGORY = '0_0'

function Find-AnimeTorrent {
    # The nyaa rows for the query. Dual audio is added to the search unless the user gave a filter or already asked for it; when that finds nothing, or nothing with dual audio, the plain query is tried too.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [string]$Filter,
        [switch]$TrustedOnly,
        [Parameter(Mandatory)][bool]$AutoDualAudio
    )

    $trust = if ($TrustedOnly) { 2 } else { 0 }
    $appended = $AutoDualAudio -and -not $Filter -and $Query -inotmatch $script:ANIME_DUAL_AUDIO_PATTERN
    $text = if ($Filter) { "$Query $Filter" } elseif ($appended) { "$Query dual audio" } else { $Query }
    Write-DlLog -Level INFO -Message "Searching nyaa.si for $text"
    $rows = @(Search-Nyaa -Query $text -Category $script:ANIME_NYAA_CATEGORY -Filter $trust)
    if ($appended -and (@($rows | Where-Object { $_.Title -imatch $script:ANIME_DUAL_AUDIO_PATTERN }).Count -eq 0)) {
        Write-DlLog -Level WARN -Message "No dual audio results for $text; searching for $Query"
        $plain = @(Search-Nyaa -Query $Query -Category $script:ANIME_NYAA_CATEGORY -Filter $trust)
        if ($plain.Count -gt 0) {
            return $plain
        }
    }
    return $rows
}

function Get-AnimeTag {
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)]$Candidate)

    $tags = @()
    if ($Candidate.Kind -eq 'batch') { $tags += 'BATCH/SEASON' }
    if ($Candidate.Kind -eq 'episode') { $tags += 'SINGLE EPISODE' }
    if ($Candidate.Preferred) { $tags += 'PREFERRED' }
    if ($Candidate.DualAudio) { $tags += 'DUAL AUDIO' }
    return $tags
}

function Get-AnimeListItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Candidate,
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][string]$Kind
    )

    $index = 0
    foreach ($candidate in $Candidate) {
        $index++
        $default = $index -eq 1
        $tags = @(Get-AnimeTag -Candidate $candidate)
        $label = "[$index] $($candidate.Name) | $($candidate.Uploader) | $($candidate.Seeders) seeders | $($candidate.Size) | score $($candidate.Score)"
        if ($tags.Count -gt 0) {
            $label += " | $($tags -join ', ')"
        }
        [pscustomobject]@{
            index = $index; title = $candidate.Name; uploader = $candidate.Uploader; seeders = $candidate.Seeders
            size = $candidate.Size; tags = $tags; score = $candidate.Score
            path = (Get-AnimeSavePath -Root $Root -TorrentName $candidate.Name -Fallback $Query -Kind $Kind); picked = $default
            label = $label + $(if ($default) { ' <- chosen without --pick' } else { '' })
        }
    }
}

function Invoke-DlAnime {
    <#
    .SYNOPSIS
    An anime series or film from nyaa.si: the best-scored torrent to qBittorrent.
    .DESCRIPTION
    Searches nyaa.si (with "dual audio" added when anime.autoAppendDualAudio is on and that finds
    something) and scores every release: batches and season packs up, single episodes down, dual
    audio and the preferred uploaders (anime.preferredUploaders) up. A series is filed into
    <anime series root>\<Show>, reusing the show's folder when it exists, with no folder of its own
    from the torrent; a movie goes loose into the anime movie root. --list shows the numbered
    torrents and downloads nothing; --pick <n> takes one.
    .PARAMETER Query
    The title to search for; quote it when it has spaces, since the kind may follow.
    .PARAMETER Kind
    series (the default) or movie: picks the library root and how the torrent is filed.
    .PARAMETER Filter
    Extra search words appended to the query; this replaces the automatic "dual audio".
    .PARAMETER TrustedOnly
    Only torrents from trusted uploaders.
    .PARAMETER List
    Show the numbered torrents (best first, the default marked) and download nothing.
    .PARAMETER Pick
    Download this torrent from the --list numbering instead of the first.
    .PARAMETER Dest
    The library root to file under; the default is the drive registry's choice for anime series or movies.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Query,
        [Parameter(Position = 1)][ValidateSet('series', 'movie')][string]$Kind = 'series',
        [string]$Filter,
        [switch]$TrustedOnly,
        [switch]$List,
        [int]$Pick,
        [string]$Dest
    )

    $text = $Query.Trim()
    $config = Get-DlConfig -Section 'anime'
    $media = if ($Kind -eq 'movie') { 'anime_movie' } else { 'anime_series' }
    $root = Resolve-DlDestination -Media $media -Override $Dest
    $rows = @(Find-AnimeTorrent -Query $text -Filter $Filter -TrustedOnly:$TrustedOnly -AutoDualAudio ([bool]$config.autoAppendDualAudio))
    $candidates = @(Get-AnimeCandidate -Row $rows -Preferred @($config.preferredUploaders) -Max ([int]$config.maxResults))
    if ($candidates.Count -eq 0) {
        return (New-DlResult -Tool 'anime' -Status notFound -Title $text -Message "Nothing found for $text on nyaa.si.")
    }
    if ($List) {
        $items = @(Get-AnimeListItem -Candidate $candidates -Root $root -Query $text -Kind $Kind)
        $message = "$($items.Count) torrent(s). Download one with: dl anime ""$text"" $Kind --pick <n>"
        return (New-DlResult -Tool 'anime' -Status listed -Title $text -Message $message -Data @{ items = $items; destination = $root })
    }
    $number = 1
    if ($PSBoundParameters.ContainsKey('Pick')) {
        if ($Pick -lt 1 -or $Pick -gt $candidates.Count) {
            throw (New-DlUsageError -Message "--pick must be between 1 and $($candidates.Count) (see dl anime ""$text"" --list).")
        }
        $number = $Pick
    }
    $chosen = $candidates[$number - 1]
    $path = Get-AnimeSavePath -Root $root -TorrentName $chosen.Name -Fallback $text -Kind $Kind
    $layout = if ($Kind -eq 'series') { 'NoSubfolder' } else { '' }
    $data = @{ seeders = $chosen.Seeders; size = $chosen.Size; uploader = $chosen.Uploader; score = $chosen.Score; kind = $chosen.Kind }
    return (Add-DlTorrent -Tool 'anime' -Title $chosen.Name -Uri $chosen.Magnet -SavePath $path -ContentLayout $layout -Data $data)
}

Register-DlCommand -Name 'anime' -Function 'Invoke-DlAnime' -Summary 'Anime series and films from nyaa.si'
