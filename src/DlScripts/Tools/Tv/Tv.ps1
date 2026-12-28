# dl tv: a TV show. A torrent from The Pirate Bay goes to qBittorrent; KissKH (Asian drama, and the
# fallback for a weak or missing torrent) is downloaded by a background job (ADR 0012: --list, --pick).

Register-DlConfigDefaults -Section 'tv' -Values @{
    minSeeders         = 5
    maxResults         = 50
    kisskhFallback     = $true
    kisskhBaseUrl      = 'https://kisskh.co'
    kisskhSubLangs     = @('en')
    kisskhMaxEpisodeGB = 8
}

function Find-TvTorrent {
    # The ranked torrent candidates; a failed search is a warning, since KissKH may still have the show.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][int]$Max
    )

    Write-DlLog -Level INFO -Message "Looking for $Query on The Pirate Bay"
    try {
        return @(Get-TvTorrentCandidate -Row @(Search-PirateBay -Query $Query) -Query $Query -Max $Max)
    } catch {
        Write-DlLog -Level WARN -Message "The Pirate Bay search failed: $($_.Exception.Message)"
        return @()
    }
}

function Find-TvKissKH {
    # The matching KissKH search result or $null; throws when KissKH cannot be reached.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][string]$BaseUrl,
        [switch]$Strict
    )

    Write-DlLog -Level INFO -Message "Looking for $Query on KissKH"
    $results = @(Search-KissKH -Query $Query -BaseUrl $BaseUrl)
    return (@(Get-TvKissKHMatch -Query $Query -Result $results -Strict:$Strict) | Select-Object -First 1)
}

function Get-TvPlan {
    # Everything the command decides before it acts: the torrents, the KissKH drama, and which one is chosen without --pick.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [switch]$Asian
    )

    $config = Get-DlConfig -Section 'tv'
    $baseUrl = Get-KissKHBaseUrl -BaseUrl ([string]$config.kisskhBaseUrl)
    $torrents = @()
    $drama = $null
    if ($Asian) {
        $drama = Find-TvKissKH -Query $Query -BaseUrl $baseUrl
    } else {
        $torrents = @(Find-TvTorrent -Query $Query -Max ([int]$config.maxResults))
        $reason = $null
        if ($config.kisskhFallback) {
            $reason = Test-TvKissKHFallback -Torrent $torrents -MinSeeders ([int]$config.minSeeders)
        }
        if ($reason) {
            try {
                $drama = Find-TvKissKH -Query $Query -BaseUrl $baseUrl -Strict
            } catch {
                Write-DlLog -Level WARN -Message "KissKH lookup failed: $($_.Exception.Message)"
            }
            if ($drama) {
                Write-DlLog -Level WARN -Message "$reason; using KissKH: $($drama.title) ($($drama.episodesCount) episodes)"
            } elseif ($torrents.Count -gt 0) {
                Write-DlLog -Level WARN -Message "$reason, and KissKH has no exact match; continuing with the torrent"
            }
        }
    }
    $mode = if ($drama) { 'kisskh' } elseif ($torrents.Count -gt 0) { 'torrent' } else { 'none' }
    return [pscustomobject]@{ Query = $Query; Torrents = $torrents; Drama = $drama; BaseUrl = $baseUrl; Mode = $mode }
}

function Format-TvTorrentTag {
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowEmptyString()][string]$Kind = '')

    switch ($Kind) {
        'complete-series' { return @('COMPLETE SERIES') }
        'multi-season' { return @('MULTIPLE SEASONS') }
        'season-pack' { return @('SEASON PACK') }
        'episode' { return @('SINGLE EPISODE') }
        default { return @() }
    }
}

function Write-TvMismatchWarning {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Candidate, [Parameter(Mandatory)][string]$Query)

    Write-DlLog -Level WARN -Message """$($Candidate.Name)"" may be a different show than ""$Query"" (its folder would be: $(Get-TvShowName -TorrentName $Candidate.Name))"
}

function Get-TvListItem {
    # The numbered options: the torrents best first, then the KissKH drama when there is one.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][string]$Root
    )

    $index = 0
    foreach ($torrent in $Plan.Torrents) {
        $index++
        $path = Get-TvSavePath -Root $Root -TorrentName $torrent.Name -Fallback $Plan.Query -CompleteSeries:($torrent.Kind -eq 'complete-series')
        $tags = @(Format-TvTorrentTag -Kind $torrent.Kind)
        $default = $Plan.Mode -eq 'torrent' -and $index -eq 1
        if ($default -and $torrent.Match -lt 2) {
            Write-TvMismatchWarning -Candidate $torrent -Query $Plan.Query
        }
        $text = "[$index] $($torrent.Name) | $($torrent.Seeders) seeders | $($torrent.Size)"
        if ($tags.Count -gt 0) {
            $text += " | $($tags -join ', ')"
        }
        [pscustomobject]@{
            index = $index; kind = 'torrent'; title = $torrent.Name; seeders = $torrent.Seeders; size = $torrent.Size
            tags = $tags; score = $torrent.Score; titleMatch = ($torrent.Match -eq 2); path = $path; picked = $default
            label = $text + $(if ($default) { ' <- chosen without --pick' } else { '' })
        }
    }
    if ($Plan.Drama) {
        $index++
        $folder = Get-TvDramaFolder -Root $Root -Title ([string]$Plan.Drama.title)
        $default = $Plan.Mode -eq 'kisskh'
        [pscustomobject]@{
            index = $index; kind = 'kisskh'; title = [string]$Plan.Drama.title; episodes = [int]$Plan.Drama.episodesCount
            path = $folder; picked = $default
            label = "[$index] KissKH: $($Plan.Drama.title) ($($Plan.Drama.episodesCount) episodes) -> $folder" + $(if ($default) { ' <- chosen without --pick' } else { '' })
        }
    }
}

function Resolve-TvPick {
    # --pick n: a torrent candidate, or 'kisskh' for the last number when the drama matched.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][int]$Pick
    )

    $total = $Plan.Torrents.Count + $(if ($Plan.Drama) { 1 } else { 0 })
    if ($Pick -lt 1 -or $Pick -gt $total) {
        throw (New-DlUsageError -Message "--pick must be between 1 and $total (see dl tv ""$($Plan.Query)"" --list).")
    }
    if ($Pick -le $Plan.Torrents.Count) {
        return $Plan.Torrents[$Pick - 1]
    }
    return 'kisskh'
}

function Start-TvTorrent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)]$Candidate,
        [Parameter(Mandatory)][string]$Root
    )

    $path = Get-TvSavePath -Root $Root -TorrentName $Candidate.Name -Fallback $Plan.Query -CompleteSeries:($Candidate.Kind -eq 'complete-series')
    if ($Candidate.Match -lt 2) {
        Write-TvMismatchWarning -Candidate $Candidate -Query $Plan.Query
    }
    $data = @{ seeders = $Candidate.Seeders; size = $Candidate.Size; kind = $Candidate.Kind; titleMatch = ($Candidate.Match -eq 2) }
    return (Add-DlTorrent -Tool 'tv' -Title $Candidate.Name -Uri $Candidate.Magnet -SavePath $path -Data $data)
}

function New-TvStartedResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [AllowEmptyCollection()][string[]]$NotReleased = @()
    )

    $data = @{
        jobId = $Job.id; show = $Job.title; episodes = @($Job.state.items).Count; destination = $Job.destination
        notReleased = @($NotReleased); bytes = $(if ($Job.progress.unit -eq 'bytes') { [long]$Job.progress.total } else { $null })
    }
    return (New-DlResult -Tool 'tv' -Status started -Title $Job.title -Message "Check: dl status $($Job.id)" -Data $data)
}

function Start-TvKissKH {
    # Scans the episodes (range, files on disk, sizes) and starts the job for what is left.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][string]$Root,
        [AllowEmptyString()][string]$Range = ''
    )

    $drama = Get-KissKHDrama -Id ([long]$Plan.Drama.id) -BaseUrl $Plan.BaseUrl
    $title = if ($drama.title) { [string]$drama.title } else { [string]$Plan.Drama.title }
    $selection = Select-TvEpisode -Drama $drama -Range $Range
    if ($selection.Skipped -gt 0) {
        Write-DlLog -Level INFO -Message "Skipped $($selection.Skipped) fractional episode(s) (recaps and specials)"
    }
    if (@($selection.Episodes).Count -eq 0) {
        $where = if ($Range) { " in $Range" } else { '' }
        return (New-DlResult -Tool 'tv' -Status notFound -Title $title -Message "No episodes of $title on KissKH$where.")
    }
    $folder = Get-TvDramaFolder -Root $Root -Title $title
    $scan = Get-TvEpisodeScan -Episode @($selection.Episodes) -Title $title -Folder $folder -BaseUrl $Plan.BaseUrl
    $items = @($scan.Items)
    if ($items.Count -eq 0) {
        if ($scan.OnDisk -eq 0) {
            return (New-DlResult -Tool 'tv' -Status notFound -Title $title -Message "No released episodes of $title yet: $($scan.NotReleased -join ', ').")
        }
        return (New-DlResult -Tool 'tv' -Status upToDate -Title $title -Message "$title is up to date: $($scan.OnDisk) episode(s) are already in $folder." -Data @{ destination = $folder })
    }
    $split = Split-DlJobItem -Tool 'tv' -Destination $folder -Item $items -Key 'id'
    if ($split.Free.Count -eq 0) {
        return (New-TvStartedResult -Job $split.Job -NotReleased @($scan.NotReleased))
    }
    $items = @($split.Free)
    $config = Get-DlConfig -Section 'tv'
    $known = @($items | Where-Object { $_.sizeBytes -gt 0 }).Count -eq $items.Count
    $bytes = [long](@($items | ForEach-Object { $_.sizeBytes } | Measure-Object -Sum).Sum)
    $state = @{
        show = $title; dramaId = [long]$drama.id; baseUrl = $Plan.BaseUrl; subLangs = @($config.kisskhSubLangs)
        maxEpisodeGB = [double]$config.kisskhMaxEpisodeGB; items = $items
    }
    $job = New-DlJob -Tool 'tv' -Title $title -Destination $folder -Unit $(if ($known) { 'bytes' } else { 'items' }) `
        -Total $(if ($known) { $bytes } else { $items.Count }) -State $state
    Start-DlJob -Job $job | Out-Null
    Write-DlLog -Level SUCCESS -Message "Background job started: $title ($($items.Count) episodes)"
    return (New-TvStartedResult -Job $job -NotReleased @($scan.NotReleased))
}

function Invoke-DlTv {
    <#
    .SYNOPSIS
    A TV show: a torrent to qBittorrent, or KissKH episodes by a background job.
    .DESCRIPTION
    Searches The Pirate Bay and files the best torrent under <TV>\<Show>\Season NN. When no torrent
    has enough seeders (tv.minSeeders) and KissKH has the exact title, KissKH is used instead;
    --asian goes straight to KissKH. KissKH episodes are downloaded by a job (check it with dl
    status <id>); rerunning skips episodes already on disk, and returns the unfinished job that has
    the rest instead of starting a second one. Torrents whose show name is the query
    come first; when the one that would be downloaded has another show's name, a warning says so and
    the download still goes ahead. --list shows the numbered options and downloads nothing; --pick <n> takes one.
    .PARAMETER Query
    The show's title.
    .PARAMETER Asian
    Use KissKH only (loose title matching), never the torrents.
    .PARAMETER Episodes
    KissKH only: 3, 1-4 or 5- (from 5 to the end). The default is every released episode.
    .PARAMETER List
    Show the numbered options (torrents best first, then KissKH when it has the title) and download nothing.
    .PARAMETER Pick
    Download this option from the --list numbering instead of the default.
    .PARAMETER Dest
    The library root to file under; the default is the drive registry's choice for tv.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query,
        [switch]$Asian,
        [string]$Episodes,
        [switch]$List,
        [int]$Pick,
        [string]$Dest
    )

    $text = $Query.Trim()
    [void](ConvertFrom-TvEpisodeRange -Range $Episodes)
    $picked = $PSBoundParameters.ContainsKey('Pick')
    $root = Resolve-DlDestination -Media tv -Override $Dest
    $plan = Get-TvPlan -Query $text -Asian:$Asian
    if ($plan.Mode -eq 'none') {
        return (New-DlResult -Tool 'tv' -Status notFound -Title $text -Message "Nothing found for $text on The Pirate Bay or KissKH.")
    }
    if ($List) {
        $items = @(Get-TvListItem -Plan $plan -Root $root)
        $message = "$($items.Count) option(s). Download one with: dl tv ""$text"" --pick <n>"
        return (New-DlResult -Tool 'tv' -Status listed -Title $text -Message $message -Data @{ items = $items; destination = $root })
    }
    $choice = if ($picked) { Resolve-TvPick -Plan $plan -Pick $Pick } elseif ($plan.Mode -eq 'kisskh') { 'kisskh' } else { $plan.Torrents[0] }
    if ($choice -eq 'kisskh') {
        return (Start-TvKissKH -Plan $plan -Root $root -Range $Episodes)
    }
    if ($Episodes) {
        Write-DlLog -Level WARN -Message '--episodes only applies to KissKH; ignored for a torrent'
    }
    return (Start-TvTorrent -Plan $plan -Candidate $choice -Root $root)
}

function Invoke-DlTvControl {
    <#
    .SYNOPSIS
    dl pause and dl remove for a tv job: remove deletes the partial downloads of every episode not done (a finished .ts stays).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][ValidateSet('check', 'pause', 'remove')][string]$Action
    )

    if ($Action -ne 'remove' -or -not (Test-Path -LiteralPath $Job.destination -PathType Container)) {
        return
    }
    $files = @(Get-ChildItem -LiteralPath $Job.destination -File -Force)
    foreach ($item in @($Job.state.items | Where-Object { $_.status -ne 'done' })) {
        $stem = Get-TvEpisodeStem -Title $Job.state.show -Number $item.number
        # Literal prefixes: episode names hold brackets, which wildcards would read as patterns.
        $prefixes = @("$stem.mp4.part", "$stem.ts.part", "$stem.ts.piece")
        foreach ($file in $files) {
            if (@($prefixes | Where-Object { $file.Name.StartsWith($_, [System.StringComparison]::Ordinal) }).Count -gt 0) {
                Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
            }
        }
    }
    Remove-DlEmptyShowFolder -Path $Job.destination
}

Register-DlCommand -Name 'tv' -Function 'Invoke-DlTv' -Summary 'TV shows from The Pirate Bay and KissKH' -Worker 'Invoke-DlTvJob' -Control 'Invoke-DlTvControl'
