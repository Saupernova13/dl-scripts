# dl manga: a manga, manhwa or manhua. Volume torrents from nyaa.si go to qBittorrent; chapters from
# Weeb Central are written by a background job, one .cbz per chapter (ADR 0012: --list, --pick).

Register-DlConfigDefaults -Section 'manga' -Values @{ minSeeds = 5; chapterDelayMs = 500 }

function Find-MangaSeries {
    # The matched Weeb Central series, or $null; an unreachable site is a warning, since torrents may still work.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Query)

    Write-DlLog -Level INFO -Message "Looking for $Query on Weeb Central"
    try {
        $hit = Select-MangaSeries -Results @(Search-WeebCentral -Query $Query) -Query $Query
        if ($hit) {
            $series = Get-WeebCentralSeries -Id $hit.Id
            Write-DlLog -Level INFO -Message "Weeb Central: $($series.Title) ($($series.Type), $($series.Status))"
            return $series
        }
    } catch {
        Write-DlLog -Level WARN -Message "Weeb Central is not reachable: $($_.Exception.Message)"
    }
    Write-DlLog -Level INFO -Message "No Weeb Central match for $Query"
}

function Get-MangaPlan {
    # Everything the command decides before it acts: the series, the shelf and folder, the nyaa candidates and the default torrent.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][string]$Root,
        [string]$Shelf,
        [switch]$ForceChapters,
        [switch]$Volumes,
        [switch]$NeedAll
    )

    $series = Find-MangaSeries -Query $Query
    $shelfName = Get-MangaShelf -Override $Shelf -Series $series
    $folder = Get-MangaSeriesFolder -Root $Root -Shelf $shelfName -Title $(if ($series) { $series.Title } else { '' }) -Query $Query
    $candidates = @()
    $pick = $null
    if ($NeedAll -or $Volumes -or (-not $ForceChapters -and -not ($shelfName -ne 'Manga' -and $series))) {
        Write-DlLog -Level INFO -Message "Looking for $Query on nyaa.si"
        try {
            $candidates = @(Get-MangaNyaaCandidate -Query $Query | Select-Object -First $script:MANGA_LIST_MAX)
        } catch {
            Write-DlLog -Level WARN -Message "nyaa.si is not reachable: $($_.Exception.Message)"
        }
        $minSeeds = if ($Volumes) { 1 } else { [int](Get-DlConfig -Section 'manga').minSeeds }
        $pick = Select-MangaNyaaPick -Candidates $candidates -MinSeeds $minSeeds
    }
    $mode = Get-MangaMode -ForceChapters:$ForceChapters -ForceVolumes:$Volumes -Shelf $shelfName -HasWeebCentral ([bool]$series) -HasNyaa ([bool]$pick)
    return [pscustomobject]@{
        Query = $Query; Series = $series; Shelf = $shelfName; Folder = $folder; SeriesName = (Split-Path -Leaf $folder)
        Candidates = $candidates; Pick = $pick; Mode = $mode
    }
}

function Format-MangaListLabel {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)][string]$Text,
        [switch]$Default
    )

    $label = "[$Index] $Text"
    if ($Default) { $label += ' <- chosen without --pick' }
    return $label
}

function Get-MangaListItem {
    # The numbered options: the Weeb Central chapters first when matched, then the nyaa candidates.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Plan)

    $index = 0
    if ($Plan.Series) {
        $index++
        $count = @(Get-WeebCentralChapterList -SeriesId $Plan.Series.Id).Count
        $text = "Weeb Central chapters: $($Plan.Series.Title) ($($Plan.Series.Type), $($Plan.Series.Status), $count chapters, shelf $($Plan.Shelf)) -> $($Plan.Folder)"
        $default = $Plan.Mode -eq 'chapters'
        [pscustomobject]@{
            index = $index; kind = 'chapters'; title = $Plan.Series.Title; type = $Plan.Series.Type; status = $Plan.Series.Status
            chapters = $count; shelf = $Plan.Shelf; url = $Plan.Series.Url; path = $Plan.Folder; picked = $default
            label = Format-MangaListLabel -Index $index -Text $text -Default:$default
        }
    }
    foreach ($candidate in $Plan.Candidates) {
        $index++
        $verified = switch ($candidate.Verified) { $true { 'comic files' } $false { 'rejected: not comic files' } default { 'not checked' } }
        $default = $Plan.Mode -eq 'torrent' -and $candidate.Id -eq $Plan.Pick.Id
        [pscustomobject]@{
            index = $index; kind = 'torrent'; title = $candidate.Title; seeders = $candidate.Seeders; size = $candidate.Size
            url = $candidate.Url; files = $verified; shelf = $Plan.Shelf; path = $Plan.Folder; picked = $default
            label = Format-MangaListLabel -Index $index -Text "$($candidate.Title) | $($candidate.Seeders) seeders | $($candidate.Size) | $verified | $($candidate.Url)" -Default:$default
        }
    }
}

function Start-MangaTorrent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)]$Candidate
    )

    $data = @{ seeders = $Candidate.Seeders; size = $Candidate.Size; shelf = $Plan.Shelf }
    return (Add-DlTorrent -Tool 'manga' -Title $Candidate.Title -Uri $Candidate.Magnet -SavePath $Plan.Folder -Data $data)
}

function New-MangaJobItem {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Chapter)

    return [pscustomobject]@{ id = $Chapter.Id; label = $Chapter.Label; number = $Chapter.NumberText; special = [bool]$Chapter.IsSpecial; status = 'pending'; error = '' }
}

function New-MangaStartedResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $data = @{ jobId = $Job.id; series = $Job.title; shelf = $Job.state.shelf; chapters = @($Job.state.items).Count; destination = $Job.destination }
    return (New-DlResult -Tool 'manga' -Status started -Title $Job.title -Message "Check: dl status $($Job.id)" -Data $data)
}

function Start-MangaChapter {
    # Builds the chapters still to fetch, skipping the .cbz files already there, and starts the job for them.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Plan,
        [Nullable[double]]$From = $null,
        [Nullable[double]]$To = $null
    )

    $title = $Plan.Series.Title
    $all = @(Get-WeebCentralChapterList -SeriesId $Plan.Series.Id)
    $selected = @(Select-MangaChapter -Chapters $all -From $From -To $To)
    if ($selected.Count -eq 0) {
        $range = if ($null -ne $From -or $null -ne $To) { ' in that range' } else { '' }
        return (New-DlResult -Tool 'manga' -Status notFound -Title $title -Message "No chapters on Weeb Central for $title$range.")
    }
    $todo = @($selected | Where-Object { -not (Test-Path -LiteralPath (Get-MangaChapterPath -Folder $Plan.Folder -Series $Plan.SeriesName -Chapter $_)) })
    if ($todo.Count -eq 0) {
        return (New-DlResult -Tool 'manga' -Status upToDate -Title $title -Message "$title is up to date: all $($selected.Count) chapters are already in $($Plan.Folder).")
    }
    $items = @($todo | ForEach-Object { New-MangaJobItem -Chapter $_ })
    $split = Split-DlJobItem -Tool 'manga' -Destination $Plan.Folder -Item $items -Key 'id'
    if ($split.Free.Count -eq 0) {
        return (New-MangaStartedResult -Job $split.Job)
    }
    $items = @($split.Free)
    $state = @{ series = $Plan.Series; seriesName = $Plan.SeriesName; shelf = $Plan.Shelf; items = $items }
    $job = New-DlJob -Tool 'manga' -Title $title -Destination $Plan.Folder -Unit items -Total $items.Count -State $state
    Start-DlJob -Job $job | Out-Null
    Write-DlLog -Level SUCCESS -Message "Background job started: $title ($($items.Count) chapters)"
    return (New-MangaStartedResult -Job $job)
}

function Resolve-MangaPick {
    # --pick n: the chapters (option 1 when the series matched) or the nyaa candidate with that number.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][int]$Pick
    )

    $offset = if ($Plan.Series) { 1 } else { 0 }
    $total = $offset + $Plan.Candidates.Count
    if ($Pick -lt 1 -or $Pick -gt $total) {
        throw (New-DlUsageError -Message "--pick must be between 1 and $total (see dl manga ""$($Plan.Query)"" --list).")
    }
    if ($offset -eq 1 -and $Pick -eq 1) {
        return 'chapters'
    }
    return $Plan.Candidates[$Pick - 1 - $offset]
}

function Invoke-DlManga {
    <#
    .SYNOPSIS
    A manga, manhwa or manhua: volume torrents to qBittorrent or chapters as .cbz files by a background job.
    .DESCRIPTION
    Matches the title on Weeb Central (chapters, shelf by its type) and searches nyaa.si (volume
    torrents). A Manga series prefers a torrent with enough seeders; Manhwa and Webtoons prefer
    chapters. --chapters, --from, --to or --volumes force one source. Chapters are written by a job
    (check it with dl status <id>); rerunning skips chapters already on disk, so it doubles as an
    update, and a rerun while its job is unfinished returns that job. --list shows the numbered options and downloads nothing; --pick <n> takes one.
    .PARAMETER Query
    The title.
    .PARAMETER Chapters
    Download Weeb Central chapters (needs a match there).
    .PARAMETER Volumes
    Download a nyaa.si volume torrent (needs one with comic files and at least one seeder).
    .PARAMETER From
    The first chapter number to download; implies --chapters. Specials are skipped when a range is given.
    .PARAMETER To
    The last chapter number to download; implies --chapters.
    .PARAMETER Shelf
    Override the shelf picked from the Weeb Central type: manga, manhwa or webtoons.
    .PARAMETER List
    Show the numbered options (Weeb Central chapters first, then the torrents) and download nothing.
    .PARAMETER Pick
    Download this option from the --list numbering instead of the default.
    .PARAMETER Dest
    The library root to file under; the default is the drive registry's choice for manga.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query,
        [switch]$Chapters,
        [switch]$Volumes,
        [double]$From,
        [double]$To,
        [ValidateSet('manga', 'manhwa', 'webtoons')][string]$Shelf,
        [switch]$List,
        [int]$Pick,
        [string]$Dest
    )

    $text = $Query.Trim()
    $fromChapter = if ($PSBoundParameters.ContainsKey('From')) { $From } else { $null }
    $toChapter = if ($PSBoundParameters.ContainsKey('To')) { $To } else { $null }
    $forceChapters = $Chapters -or $null -ne $fromChapter -or $null -ne $toChapter
    if ($forceChapters -and $Volumes) {
        throw (New-DlUsageError -Message '--chapters (or --from/--to) and --volumes cannot be combined.')
    }
    $picked = $PSBoundParameters.ContainsKey('Pick')
    $root = Resolve-DlDestination -Media manga -Override $Dest
    $plan = Get-MangaPlan -Query $text -Root $root -Shelf $Shelf -ForceChapters:$forceChapters -Volumes:$Volumes -NeedAll:($List -or $picked)
    if (($List -or $picked) -and -not $plan.Series -and $plan.Candidates.Count -eq 0) {
        return (New-DlResult -Tool 'manga' -Status notFound -Title $text -Message "Nothing found for $text on Weeb Central or nyaa.si.")
    }
    if ($List) {
        $items = @(Get-MangaListItem -Plan $plan)
        $message = "$($items.Count) option(s). Download one with: dl manga ""$text"" --pick <n>"
        return (New-DlResult -Tool 'manga' -Status listed -Title $text -Message $message -Data @{ items = $items; destination = $root })
    }
    $choice = if ($picked) { Resolve-MangaPick -Plan $plan -Pick $Pick } else { $plan.Mode }
    switch ($choice) {
        'need-weebcentral' { return (New-DlResult -Tool 'manga' -Status notFound -Title $text -Message "Chapters need a Weeb Central match, and none was found for $text.") }
        'need-nyaa' { return (New-DlResult -Tool 'manga' -Status notFound -Title $text -Message "No usable nyaa.si torrent with comic files and seeders for $text.") }
        'none' { return (New-DlResult -Tool 'manga' -Status notFound -Title $text -Message "Nothing found for $text on Weeb Central or nyaa.si.") }
        'chapters' { return (Start-MangaChapter -Plan $plan -From $fromChapter -To $toChapter) }
        'torrent' { return (Start-MangaTorrent -Plan $plan -Candidate $plan.Pick) }
        default { return (Start-MangaTorrent -Plan $plan -Candidate $choice) }
    }
}

function Invoke-DlMangaControl {
    <#
    .SYNOPSIS
    dl pause and dl remove for a manga job: remove deletes the .cbz.part of every chapter not done.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][ValidateSet('check', 'pause', 'remove')][string]$Action
    )

    if ($Action -ne 'remove') {
        return
    }
    foreach ($item in @($Job.state.items | Where-Object { $_.status -ne 'done' })) {
        $chapter = ConvertTo-MangaChapter -Item $item
        $path = Get-MangaChapterPath -Folder $Job.destination -Series $Job.state.seriesName -Chapter $chapter
        Remove-Item -LiteralPath "$path.part" -Force -ErrorAction SilentlyContinue
    }
}

Register-DlCommand -Name 'manga' -Function 'Invoke-DlManga' -Summary 'Manga, manhwa and manhua from Weeb Central and nyaa.si' -Worker 'Invoke-DlMangaJob' -Control 'Invoke-DlMangaControl'
