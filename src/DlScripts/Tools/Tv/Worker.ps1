# The tv background worker: the KissKH episodes of a job, one at a time, resumable. A done item or
# one whose video is on disk is skipped, a partial download continues, and one failing episode does
# not stop the rest.

function Get-TvTotal {
    # What the job counts: bytes of every item, or the number of items when sizes were unknown.
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Item,
        [Parameter(Mandatory)][bool]$Bytes
    )

    if (-not $Bytes) {
        return [long]$Item.Count
    }
    return [long](@($Item | ForEach-Object { [long]$_.sizeBytes } | Measure-Object -Sum).Sum)
}

function Get-TvDone {
    # What the finished items add up to. A resumed job starts from this, never from the saved
    # progress, or the bytes of the episode that was streaming when it died would count twice.
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Item,
        [Parameter(Mandatory)][bool]$Bytes
    )

    return (Get-TvTotal -Item @($Item | Where-Object { $_.status -eq 'done' }) -Bytes $Bytes)
}

function Save-TvVideo {
    # Streams one episode to <stem>.mp4 (an HLS stream to .ts first, remuxed when ffmpeg is there) and returns the file's path.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)]$Item,
        [Parameter(Mandatory)][string]$Stem,
        [Parameter(Mandatory)][long]$DoneBytes,
        [Parameter(Mandatory)][bool]$Bytes
    )

    $uri = Get-KissKHStreamUrl -EpisodeId $Item.id -BaseUrl $Job.state.baseUrl
    if (-not $uri) {
        throw 'not released yet'
    }
    $headers = Get-KissKHHeader -BaseUrl $Job.state.baseUrl
    $tvCap = [long]([double]$Job.state.maxEpisodeGB * 1GB)
    # Plain scriptblocks, not closures: they find $Job, $DoneBytes and $tvReport in this function's scope (names no callee reuses).
    $tvReport = $null
    if ($Bytes) {
        $tvReport = { param($done, $total) Update-DlJobProgress -Job $Job -Done ($DoneBytes + $done) }
    }
    if ($uri -match '\.m3u8(\?|#|$)') {
        $ts = "$Stem.ts"
        [void](Save-DlHlsStream -Uri $uri -Path $ts -Headers $headers -OnProgress $tvReport -MaxBytes $tvCap)
        return (ConvertTo-DlMp4 -Path $ts)
    }
    $path = "$Stem.mp4"
    $capped = { param($done, $total) Send-DlCappedProgress -OnProgress $tvReport -Done $done -Total $total -MaxBytes $tvCap }
    $session = New-DlHttpSession -Headers $headers
    try {
        [void](Save-DlHttpFile -Uri $uri -Path $path -Session $session -OnProgress $capped)
    } catch {
        if ($_.Exception.Data.Contains('DlCap')) {
            Remove-Item -LiteralPath "$path.part" -Force -ErrorAction SilentlyContinue
        }
        throw
    } finally {
        $session.Client.Dispose()
    }
    return $path
}

function Save-TvSubtitle {
    # Writes <stem>.<lang>.srt for each wanted language. A subtitle never costs the episode: failures are warnings.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)]$Item,
        [Parameter(Mandatory)][string]$Stem
    )

    try {
        $tracks = @(Get-KissKHSubtitleTrack -EpisodeId $Item.id -BaseUrl $Job.state.baseUrl)
    } catch {
        Write-DlLog -Level WARN -Message "$($Item.label) subtitles failed: $($_.Exception.Message)"
        return
    }
    foreach ($language in @($Job.state.subLangs)) {
        $track = $tracks | Where-Object { $_.land -and ([string]$_.land).ToLowerInvariant() -eq ([string]$language).ToLowerInvariant() } |
            Select-Object -First 1
        if (-not $track) {
            Write-DlLog -Level INFO -Message "$($Item.label) has no '$language' subtitle track"
            continue
        }
        try {
            $srt = Get-KissKHSubtitle -Track $track -BaseUrl $Job.state.baseUrl
            $code = ([string]$track.land) -replace '[^A-Za-z0-9_-]', ''
            Write-DlTextFile -Path "$Stem.$code.srt" -Content $srt
        } catch {
            Write-DlLog -Level WARN -Message "$($Item.label) '$language' subtitle failed: $($_.Exception.Message)"
        }
    }
}

function Get-TvOutcome {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Item,
        [Parameter(Mandatory)][string]$Folder
    )

    $failed = @($Item | Where-Object { $_.status -ne 'done' })
    if ($failed.Count -eq 0) {
        return @{ Status = 'completed'; Message = "$($Item.Count) episodes in $Folder" }
    }
    $labels = ($failed | ForEach-Object { $_.label }) -join ', '
    return @{ Status = 'failed'; Message = "$($failed.Count) of $($Item.Count) episodes failed: $labels" }
}

function Invoke-DlTvJob {
    <#
    .SYNOPSIS
    The tv worker: downloads every KissKH episode of the job that is not done yet and reports the outcome.
    .DESCRIPTION
    Returns @{ Status = 'completed' } only when every episode is saved, else failed naming the
    episodes that were not (an unreleased one included). An episode that fails is recorded on its
    item and the loop goes on. An episode whose video is already on disk counts as done.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $folder = Initialize-DlDirectory -Path $Job.destination
    $items = @($Job.state.items)
    $bytes = $Job.progress.unit -eq 'bytes'
    $total = Get-TvTotal -Item $items -Bytes $bytes
    $doneBytes = [long]0
    Update-DlJobProgress -Job $Job -Done (Get-TvDone -Item $items -Bytes $bytes) -Total $total -Current '' -Message 'downloading' -Force
    Write-DlLog -Level INFO -Message "Worker started: $($Job.title) ($($items.Count) episodes)"
    foreach ($item in $items) {
        $stem = Join-Path $folder (Get-TvEpisodeStem -Title $Job.state.show -Number $item.number)
        if ($item.status -ne 'done' -and (Find-TvEpisodeFile -Folder $folder -Stem (Split-Path -Leaf $stem))) {
            $item.status = 'done'
            Write-DlLog -Level DEBUG -Message "Skipping $($item.label): already saved"
        }
        if ($item.status -eq 'done') {
            continue
        }
        $doneBytes = Get-TvDone -Item $items -Bytes $true
        Update-DlJobProgress -Job $Job -Current $item.label -Force
        try {
            $path = Save-TvVideo -Job $Job -Item $item -Stem $stem -DoneBytes $doneBytes -Bytes $bytes
            Save-TvSubtitle -Job $Job -Item $item -Stem $stem
            $item.status = 'done'
            $item.error = ''
            Write-DlLog -Level SUCCESS -Message "Saved $(Split-Path -Leaf $path) ($(Format-DlBytes -Bytes (Get-DlFileLength -Path $path)))"
        } catch {
            $item.status = 'failed'
            $item.error = $_.Exception.Message
            Write-DlLog -Level WARN -Message "$($item.label) failed: $($_.Exception.Message)"
        }
        Update-DlJobProgress -Job $Job -Done (Get-TvDone -Item $items -Bytes $bytes) -Current '' -Force
    }
    return (Get-TvOutcome -Item $items -Folder $folder)
}
