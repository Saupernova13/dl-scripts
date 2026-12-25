# dl subs: subtitles for films that have none, and a check that the ones present are in sync.
# Candidates come from OpenSubtitles and YIFY Subtitles; one is written only when its timing is
# confirmed against the video's own audio across the whole film.

Register-DlConfigDefaults -Section 'subs' -Values @{
    language         = 'eng'
    maxTries         = 5
    openSubtitlesUrl = 'https://rest.opensubtitles.org'
    yifyUrl          = 'https://yts-subs.com'
    yifyDownloadUrl  = 'https://subtitles.yts-subs.com/subtitles'
}

function Invoke-SubsCheck {
    # -Check: verifies the subtitle files already there. Retimes the ones that can be fixed, and
    # returns $null when one cannot be verified and has no embedded stream to fall back on.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Sidecar,
        [Parameter(Mandatory)]$Audio,
        [Parameter(Mandatory)][hashtable]$Run,
        $Embedded
    )

    $notes = New-Object System.Collections.Generic.List[string]
    $retimed = New-Object System.Collections.Generic.List[string]
    $planned = $false
    $bad = $false
    $inSync = $false
    $unfit = $false
    foreach ($entry in $Sidecar) {
        $sync = Measure-SubsSyncAuto -Cue $entry.Cues -Audio $Audio
        $summary = Format-SubsSyncSummary -Sync $sync
        $name = $entry.File.Name
        if ($sync.InSync) {
            $inSync = $true
            $notes.Add("$name in sync ($summary)")
        } elseif ($entry.File.Extension -ne '.srt') {
            # Only .srt can be written: another kind is never overwritten.
            $unfit = $true
            $notes.Add("$name not in sync, left as it is ($summary)")
        } elseif ($sync.Ok -and $Run.List) {
            $planned = $true
            $notes.Add("$name would be retimed ($summary)")
        } elseif ($sync.Ok) {
            Write-SubsFile -Target $entry.File.FullName -Cue $entry.Cues -Sync $sync -KeepOriginal
            $retimed.Add($entry.File.FullName)
            $notes.Add("$name retimed ($summary)")
        } else {
            $bad = $true
            $notes.Add("$name unverified ($summary)")
        }
    }
    # It needs a replacement only when no other file fits; otherwise every check would fetch one again.
    if ($unfit -and -not ($inSync -or $planned -or $retimed.Count -gt 0)) {
        $bad = $true
    }
    $text = $notes -join ' | '
    if ($bad -and $Embedded) {
        return (New-SubsOutcome -Status upToDate -Message "embedded $($Embedded.Codec); $text")
    }
    if ($bad) {
        return $null
    }
    if ($planned) {
        return (New-SubsOutcome -Status listed -Message $text)
    }
    if ($retimed.Count -gt 0) {
        return (New-SubsOutcome -Status saved -Message $text -Path $retimed.ToArray())
    }
    return (New-SubsOutcome -Status upToDate -Message $text)
}

function Invoke-SubsVideo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$Video,
        [Parameter(Mandatory)][hashtable]$Run,
        [Parameter(Mandatory)][string]$Ffmpeg,
        [Parameter(Mandatory)][string]$Ffprobe
    )

    $info = Get-SubsVideoInfo -Path $Video.FullName -Ffprobe $Ffprobe
    if (-not $info -or $info.Duration -le 0) {
        return (New-SubsOutcome -Status failed -Message 'ffprobe could not read the file')
    }
    $language = $Run.Language
    $target = Join-Path $Video.DirectoryName "$($Video.BaseName).$language.srt"
    $embedded = @($info.Subtitles | Where-Object { -not $_.Forced -and $_.Language -in @($language, $language.Substring(0, 2)) })
    $sidecars = @(Get-SubsSidecar -Video $Video -Duration $info.Duration -Language $language)
    if (-not $Run.Force -and $embedded.Count -gt 0 -and $sidecars.Count -eq 0) {
        return (New-SubsOutcome -Status upToDate -Message "embedded $($embedded[0].Codec)")
    }
    if (-not $Run.Force -and $sidecars.Count -gt 0 -and -not $Run.Check) {
        return (New-SubsOutcome -Status upToDate -Message $sidecars[0].File.Name)
    }
    $checking = $Run.Check -and -not $Run.Force -and $sidecars.Count -gt 0
    $audio = $null
    # Listing candidates needs no audio; judging a file or trying a candidate does.
    if ($checking -or -not $Run.List) {
        $short = Get-SubsSpeechWindow -Info $info -Ffmpeg $Ffmpeg
        if (-not $short) {
            return (New-SubsOutcome -Status failed -Message 'no usable audio')
        }
        $audio = [pscustomobject]@{ Info = $info; Ffmpeg = $Ffmpeg; Short = $short; Long = $null }
    }
    if ($checking) {
        $embeddedFirst = if ($embedded.Count -gt 0) { $embedded[0] } else { $null }
        $checked = Invoke-SubsCheck -Sidecar $sidecars -Audio $audio -Run $Run -Embedded $embeddedFirst
        if ($checked) {
            return $checked
        }
        Write-DlLog -Level WARN -Message '  existing subtitle unverified, fetching a replacement'
    }
    return (Find-SubsReplacement -Video $Video -Info $info -Audio $audio -Target $target -Run $Run)
}

function Get-SubsRunStatus {
    # The run's status from its items: listed if any was listed (with -List), else saved if any
    # saved, else failed if any failed, else notFound if any notFound, else upToDate.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Item)

    foreach ($status in @('listed', 'saved', 'failed', 'notFound')) {
        if (@($Item | Where-Object { $_.status -eq $status }).Count -gt 0) {
            return $status
        }
    }
    return 'upToDate'
}

function Invoke-DlSubs {
    <#
    .SYNOPSIS
    Subtitles for films that have none, timed against the film's own audio; with --check, also verifies and fixes the ones already there.
    .DESCRIPTION
    Every video under the path with no subtitles in the language (an embedded stream, or a subtitle
    file named after it with real dialogue) gets one from OpenSubtitles or YIFY Subtitles, written as
    <video>.<language>.srt. A candidate is written only when its timing is confirmed across the
    whole film; a wrong film's subtitle fails that. OpenSubtitles limits anonymous downloads (about
    200 a day); once it refuses, the rest of the run and the next 24 hours use YIFY Subtitles only.
    Needs ffmpeg and ffprobe.
    One result covers the run, with an item per video (video, status, message, paths, label). Item
    status: saved (a new .srt, or a retimed one), upToDate (already has subtitles, or in sync),
    notFound (no subtitle found that fits), failed (ffprobe could not read the file, no audio, or a
    source error), listed (--list). The run's status is listed if any item was listed, else saved
    if any saved, else failed if any failed, else notFound if any notFound, else upToDate.
    .PARAMETER Path
    A video file, or a folder searched recursively. Spaces need no quotes.
    .PARAMETER Check
    Also verify the subtitle files already there: retime an .srt in place (the original kept as <name>.orig), or fetch a new one when a file cannot be verified or is out of sync and not an .srt.
    .PARAMETER Force
    Fetch a new subtitle even when the video already has one.
    .PARAMETER ImdbId
    The film's IMDb id (tt0095705), for a name the search cannot place; one video only.
    .PARAMETER Language
    Subtitle language, ISO 639-2 (eng); the default is the subs.language setting.
    .PARAMETER List
    Show per video what would be downloaded or retimed, and write nothing. Audio is still read to judge existing subtitles.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Path,
        [switch]$Check,
        [switch]$Force,
        [string]$ImdbId,
        [string]$Language,
        [switch]$List
    )

    $config = Get-DlConfig -Section 'subs'
    $text = $Path.Trim()
    $code = if ($Language) { $Language.Trim().ToLowerInvariant() } else { [string]$config.language }
    if ($code -notmatch '^[a-z]{3}$') {
        throw (New-DlUsageError -Message "--language must be a three-letter ISO 639-2 code such as eng, not '$code'.")
    }
    if (-not (Test-Path -LiteralPath $text)) {
        throw (New-DlUsageError -Message "Not found: $text")
    }
    $videos = @(Get-SubsVideo -Root $text)
    if ($videos.Count -eq 0) {
        return (New-DlResult -Tool 'subs' -Status notFound -Title $text -Message "No videos over 50 MB under $text.")
    }
    if ($ImdbId -and $videos.Count -gt 1) {
        throw (New-DlUsageError -Message '--imdb-id only makes sense for a single video.')
    }
    try {
        $ffmpeg = Find-DlNativeTool -Name 'ffmpeg'
        $ffprobe = Find-DlNativeTool -Name 'ffprobe'
    } catch {
        return (New-DlResult -Tool 'subs' -Status failed -Title $text -Message "ffmpeg and ffprobe are needed to check subtitle timing. $($_.Exception.Message)")
    }
    $until = Get-SubsDownloadLimitEnd
    if ($until) {
        Write-DlLog -Level WARN -Message "OpenSubtitles download limit still in effect (until $($until.ToLocalTime().ToString('yyyy-MM-dd HH:mm'))): using YIFY Subtitles only"
    }
    $run = @{
        Language = $code; ImdbId = $ImdbId; MaxTries = [int]$config.maxTries; Config = $config
        Check = [bool]$Check; Force = [bool]$Force; List = [bool]$List; OsRefused = [bool]$until
    }
    Write-DlLog -Level INFO -Message "$($videos.Count) video(s) under $text"
    $items = @()
    $number = 0
    foreach ($video in $videos) {
        $number++
        Write-DlLog -Level INFO -Message "[$number/$($videos.Count)] $($video.Name)"
        try {
            $outcome = Invoke-SubsVideo -Video $video -Run $run -Ffmpeg $ffmpeg -Ffprobe $ffprobe
        } catch {
            $outcome = New-SubsOutcome -Status failed -Message $_.Exception.Message
        }
        $level = switch ($outcome.Status) { 'saved' { 'SUCCESS' } 'failed' { 'ERROR' } 'notFound' { 'WARN' } default { 'INFO' } }
        Write-DlLog -Level $level -Message "  $($outcome.Status): $($outcome.Message)"
        $items += [pscustomobject]@{
            video = $video.FullName; status = $outcome.Status; message = $outcome.Message; paths = @($outcome.Paths)
            label = "[$number] $($video.Name): $($outcome.Status) - $($outcome.Message)"
        }
    }
    $status = Get-SubsRunStatus -Item $items
    $paths = @($items | ForEach-Object { $_.paths })
    $summary = ($items | Group-Object -Property status | Sort-Object -Property Name | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ', '
    if ($run.OsRefused -and $status -in @('notFound', 'failed')) {
        $summary += '. OpenSubtitles hit its download limit: run again in about 24 hours for the films without subtitles.'
    }
    return (New-DlResult -Tool 'subs' -Status $status -Title $text -Message $summary -Data @{ items = $items; paths = $paths })
}

Register-DlCommand -Name 'subs' -Function 'Invoke-DlSubs' -Summary 'Subtitles for films, synced to the audio'
