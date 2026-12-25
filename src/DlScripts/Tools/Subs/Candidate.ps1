# Finding a subtitle for one video: the ranked candidates from OpenSubtitles and then YIFY
# Subtitles, each downloaded, checked against the audio, and the first that fits written.
# $Run is the run's context: Language, ImdbId, MaxTries, List, Config and OsRefused (set once
# OpenSubtitles refuses a download, so nothing more is asked of it).

function New-SubsOutcome {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('saved', 'listed', 'upToDate', 'notFound', 'failed')][string]$Status,
        [Parameter(Mandatory)][string]$Message,
        [string[]]$Path = @()
    )

    return [pscustomobject]@{ Status = $Status; Message = $Message; Paths = @($Path) }
}

function Get-SubsCandidateBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Candidate
    )

    if ($Candidate.Source -eq 'yify') {
        return , (Get-YifySubsBytes -Candidate $Candidate)
    }
    return , (Get-OpenSubtitlesBytes -Candidate $Candidate)
}

function Test-SubsCandidate {
    # One candidate: download, check it reads, check its sync. Returns the saved outcome, or $null
    # (the reason goes into $Tried). A YIFY site or network failure is fail-soft.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Candidate,
        [Parameter(Mandatory)]$Audio,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Tried,
        [Parameter(Mandatory)][hashtable]$Run
    )

    $yify = $Candidate.Source -eq 'yify'
    $name = if ($yify) { "yify $($Candidate.Name)" } else { $Candidate.Name }
    if (-not $yify -and $Run.OsRefused) {
        return $null
    }
    try {
        $text = ConvertFrom-DlSubtitleBytes -Bytes (Get-SubsCandidateBytes -Candidate $Candidate)
    } catch {
        if (-not $yify) {
            if ($_.Exception.Message -notmatch 'refused the download') {
                throw
            }
            # Searching is not limited, downloads are; every further try only risks an IP block.
            $Run.OsRefused = $true
            Set-SubsDownloadLimit
            Write-DlLog -Level WARN -Message 'OpenSubtitles download limit reached: no more downloads from it this run (it lifts after about 24 hours)'
            return $null
        }
        Write-DlLog -Level WARN -Message "  YIFY Subtitles download failed: $($_.Exception.Message)"
        $Tried.Add("${name}: $($_.Exception.Message)")
        return $null
    }
    $cues = @(Get-DlCleanCues -Cues @(ConvertFrom-DlSubtitle -Text $text))
    if ($cues.Count -lt 20) {
        $Tried.Add("${name}: unreadable")
        return $null
    }
    $sync = Measure-SubsSyncAuto -Cue $cues -Audio $Audio
    $summary = Format-SubsSyncSummary -Sync $sync
    if (-not $sync.Ok) {
        Write-DlLog -Level DEBUG -Message "  rejected ${name}: $summary"
        $Tried.Add("${name}: $summary")
        return $null
    }
    Write-SubsFile -Target $Target -Cue $cues -Sync $sync -KeepOriginal
    return (New-SubsOutcome -Status saved -Message "$name ($summary)" -Path @($Target))
}

function Get-SubsYifyCandidate {
    # YIFY candidates for the film, or none when the site fails.
    [CmdletBinding()]
    param(
        [string]$ImdbNumber,
        [Parameter(Mandatory)][string]$VideoName,
        [Parameter(Mandatory)][hashtable]$Run,
        [System.Collections.Generic.List[string]]$Tried
    )

    if (-not $ImdbNumber) {
        return @()
    }
    try {
        return @(Get-YifySubsCandidate -ImdbId $ImdbNumber -VideoName $VideoName -Language $Run.Language -BaseUrl $Run.Config.yifyUrl -DownloadUrl $Run.Config.yifyDownloadUrl)
    } catch {
        Write-DlLog -Level WARN -Message "  YIFY Subtitles unavailable: $($_.Exception.Message)"
        if ($Tried) {
            $Tried.Add("yify: $($_.Exception.Message)")
        }
        return @()
    }
}

function Find-SubsReplacement {
    <#
    .SYNOPSIS
    Tries the ranked candidates for a video (OpenSubtitles, then YIFY Subtitles) until one is confirmed in sync, and writes it; with List in the run, only says what it would try.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$Video,
        [Parameter(Mandatory)]$Info,
        $Audio,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][hashtable]$Run
    )

    $found = Find-OpenSubtitles -Path $Video.FullName -Language $Run.Language -ImdbId $Run.ImdbId -Duration $Info.Duration -Fps $Info.Fps -BaseUrl $Run.Config.openSubtitlesUrl
    $label = if ($found.ImdbId) { "tt$($found.ImdbId.PadLeft(7, '0'))" } else { 'no IMDb match' }
    Write-DlLog -Level INFO -Message "  $(@($found.Candidates).Count) candidate(s), $label"
    $tried = New-Object System.Collections.Generic.List[string]
    $os = @($found.Candidates | Select-Object -First $Run.MaxTries)
    if ($Run.List) {
        $yify = @(Get-SubsYifyCandidate -ImdbNumber $found.ImdbId -VideoName $Video.BaseName -Run $Run | Select-Object -First $Run.MaxTries)
        if ($os.Count -eq 0 -and $yify.Count -eq 0) {
            return (New-SubsOutcome -Status notFound -Message "no subtitles found ($label)")
        }
        foreach ($candidate in @($os) + @($yify)) {
            Write-DlLog -Level INFO -Message "  would try: $($candidate.Source) $($candidate.Name) (score $($candidate.Score))"
        }
        return (New-SubsOutcome -Status listed -Message "would try $($os.Count) OpenSubtitles + $($yify.Count) YIFY candidates ($label)")
    }
    foreach ($candidate in $os) {
        $outcome = Test-SubsCandidate -Candidate $candidate -Audio $Audio -Target $Target -Tried $tried -Run $Run
        if ($outcome) {
            return $outcome
        }
    }
    $yify = @(Get-SubsYifyCandidate -ImdbNumber $found.ImdbId -VideoName $Video.BaseName -Run $Run -Tried $tried | Select-Object -First $Run.MaxTries)
    foreach ($candidate in $yify) {
        $outcome = Test-SubsCandidate -Candidate $candidate -Audio $Audio -Target $Target -Tried $tried -Run $Run
        if ($outcome) {
            return $outcome
        }
    }
    if ($os.Count -eq 0 -and $yify.Count -eq 0 -and $tried.Count -eq 0) {
        return (New-SubsOutcome -Status notFound -Message "no subtitles found ($label)")
    }
    $message = "none of $($tried.Count) in sync: " + ($tried -join ' | ')
    if ($Run.OsRefused -and $os.Count -gt 0) {
        $message += '; OpenSubtitles skipped (download limit), run again later'
    }
    return (New-SubsOutcome -Status notFound -Message $message)
}
