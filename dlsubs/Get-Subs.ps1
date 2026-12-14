# dlsubs - fetch subtitles for films that have none, and check that they are in sync.
#
#   Get-Subs.ps1 -Path <file or folder> [-Check] [-Force] [-DryRun] [-ImdbId tt0095705]
#                [-Language eng] [-MaxTries 5] [-Json]
#
# Default: every video under -Path with no subtitles in -Language gets one from
# OpenSubtitles (or YIFY Subtitles), aligned to the video's own audio and written as <video>.<lang>.srt.
# Nothing is written unless the timing is confirmed across the whole film.
#
# -Check  also verifies the external subtitles that are already there: fixes their timing
#         in place (original kept as <name>.orig), or replaces one that cannot be verified.
# -Force  fetches a new subtitle even when the video already has one.

[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string]$Path,
    [string]$Language = 'eng',
    [string]$ImdbId,
    [switch]$Check,
    [switch]$Force,
    [switch]$DryRun,
    [int]$MaxTries = 5,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Srt.ps1')
. (Join-Path $PSScriptRoot 'OpenSubtitles.ps1')
. (Join-Path $PSScriptRoot 'YifySubs.ps1')
. (Join-Path $PSScriptRoot 'Sync.ps1')

$script:VideoExtensions = @('.mkv', '.mp4', '.m4v', '.avi', '.mov', '.wmv', '.ts', '.webm')
$script:SubExtensions = @('.srt', '.ass', '.ssa', '.vtt')
$script:DlSubsOsRefused = Test-DlSubsDownloadLimit

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    if ($Json -and $Level -ne 'ERROR') { return }
    $color = switch ($Level) { 'SUCCESS' { 'Green' } 'WARN' { 'Yellow' } 'ERROR' { 'Red' } 'DEBUG' { 'Gray' } default { 'Cyan' } }
    if ($Level -eq 'DEBUG' -and $VerbosePreference -ne 'Continue') { return }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor $color
}

function Get-DlVideos {
    param([string]$Root)
    $item = Get-Item -LiteralPath $Root
    if (-not $item.PSIsContainer) { return @($item) }
    Get-ChildItem -LiteralPath $Root -Recurse -File |
        Where-Object { $script:VideoExtensions -contains $_.Extension.ToLowerInvariant() -and
                       $_.Length -gt 50MB -and $_.BaseName -notmatch '(?i)\bsample\b' } |
        Sort-Object FullName
}

# Subtitle files next to a video that hold real dialogue in the wanted language, not a
# release group's advert.
function Get-DlSidecars {
    param([IO.FileInfo]$Video, [double]$Duration)
    $dir = $Video.Directory
    $videosHere = @($dir.GetFiles() | Where-Object { $script:VideoExtensions -contains $_.Extension.ToLowerInvariant() -and $_.Length -gt 50MB })
    foreach ($f in $dir.GetFiles()) {
        if ($script:SubExtensions -notcontains $f.Extension.ToLowerInvariant()) { continue }
        if ($videosHere.Count -gt 1 -and -not $f.Name.StartsWith($Video.BaseName, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $text = ConvertFrom-DlSubtitleBytes ([IO.File]::ReadAllBytes($f.FullName))
        $cues = @(Get-DlCleanCues @(ConvertFrom-DlSrt $text))
        if ($cues.Count -lt 40 -or $cues[-1].End -lt 0.5 * $Duration) { continue }
        $tagged = $f.BaseName.Substring([math]::Min($f.BaseName.Length, $Video.BaseName.Length)) -match "(?i)(^|[._ -])($Language|$($Language.Substring(0,2))|english)([._ -]|$)"
        if (-not $tagged) {
            if ($Language -ne 'eng' -or (Get-DlEnglishScore (($cues | ForEach-Object Text) -join ' ')) -lt 0.15) { continue }
        }
        [pscustomobject]@{ File = $f; Cues = $cues }
    }
}

function Write-DlSubtitleFile {
    param([string]$Target, [object[]]$Cues, [object]$Sync, [switch]$KeepOriginal)
    if ($KeepOriginal -and (Test-Path -LiteralPath $Target) -and -not (Test-Path -LiteralPath "$Target.orig")) {
        Copy-Item -LiteralPath $Target -Destination "$Target.orig"
    }
    $text = ConvertTo-DlSrt -Cues $Cues -Scale $Sync.Scale -Offset $Sync.Offset
    [IO.File]::WriteAllText($Target, $text, (New-Object Text.UTF8Encoding($false)))
}

# One candidate: download, check it reads, check its sync. Returns the added-result or $null
# (the reason goes into $Tried). A YIFY site or network failure is fail-soft.
function Invoke-DlCandidate {
    param([object]$Candidate, [object]$Audio, [string]$Target, [System.Collections.Generic.List[string]]$Tried)
    $name = if ($Candidate.Source -eq 'yify') { "yify $($Candidate.Name)" } else { $Candidate.Name }
    if ($Candidate.Source -ne 'yify' -and $script:DlSubsOsRefused) { return $null }
    try {
        $text = Get-DlSubtitleText $Candidate
    } catch {
        if ($Candidate.Source -ne 'yify') {
            if ($_.Exception.Message -notmatch 'refused the download') { throw }
            # Searching is not limited, downloads are; every further try only risks an IP block.
            $script:DlSubsOsRefused = $true
            Set-DlSubsDownloadLimit
            Write-Log 'OpenSubtitles download limit reached: no more downloads from it this run (it lifts after about 24 hours)' 'WARN'
            return $null
        }
        Write-Log "  YIFY Subtitles download failed: $($_.Exception.Message)" 'WARN'
        $Tried.Add("${name}: $($_.Exception.Message)")
        return $null
    }
    $cues = @(Get-DlCleanCues @(ConvertFrom-DlSrt $text))
    if ($cues.Count -lt 20) { $Tried.Add("${name}: unreadable"); return $null }
    $sync = Measure-DlSubtitleSyncAuto -Cues $cues -Audio $Audio
    $summary = Format-DlSyncSummary $sync
    if (-not $sync.Ok) {
        Write-Log "  rejected ${name}: $summary" 'DEBUG'
        $Tried.Add("${name}: $summary")
        return $null
    }
    Write-DlSubtitleFile -Target $Target -Cues $cues -Sync $sync -KeepOriginal
    return @{ Status = 'added'; Detail = "$name ($summary)"; Subtitle = $Target }
}

# YIFY candidates for the film, or none when the site fails.
function Get-DlYifyFallback {
    param([string]$ImdbNumber, [string]$VideoName, [System.Collections.Generic.List[string]]$Tried)
    if (-not $ImdbNumber) { return @() }
    try {
        return @(Get-DlYifyCandidates -ImdbId $ImdbNumber -VideoName $VideoName -Language $Language)
    } catch {
        Write-Log "  YIFY Subtitles unavailable: $($_.Exception.Message)" 'WARN'
        if ($Tried) { $Tried.Add("yify: $($_.Exception.Message)") }
        return @()
    }
}

# Tries the ranked candidates (OpenSubtitles, then YIFY Subtitles) until one is confirmed in
# sync, then writes it.
function Add-DlSubtitle {
    param([IO.FileInfo]$Video, [object]$Info, [object]$Audio, [string]$Target)
    $found = Find-DlSubtitles -Path $Video.FullName -Language $Language -ImdbId $ImdbId -Duration $Info.Duration -Fps $Info.Fps
    $label = if ($found.ImdbId) { "tt$($found.ImdbId.PadLeft(7, '0'))" } else { 'no IMDb match' }
    Write-Log "  $(@($found.Candidates).Count) candidate(s), $label"
    $tried = New-Object System.Collections.Generic.List[string]
    $os = @($found.Candidates | Select-Object -First $MaxTries)
    if ($DryRun) {
        $yify = @(Get-DlYifyFallback $found.ImdbId $Video.BaseName $null | Select-Object -First $MaxTries)
        if (-not $os.Count -and -not @($yify).Count) { return @{ Status = 'failed'; Detail = "no subtitles found ($label)" } }
        foreach ($c in @($os) + @($yify)) { Write-Log "  would try: $($c.Source) $($c.Name) (score $($c.Score))" }
        return @{ Status = 'dry-run'; Detail = "$($os.Count) OpenSubtitles + $(@($yify).Count) YIFY candidates" }
    }
    foreach ($c in $os) {
        $r = Invoke-DlCandidate $c $Audio $Target $tried
        if ($r) { return $r }
    }
    $yify = @(Get-DlYifyFallback $found.ImdbId $Video.BaseName $tried | Select-Object -First $MaxTries)
    foreach ($c in $yify) {
        $r = Invoke-DlCandidate $c $Audio $Target $tried
        if ($r) { return $r }
    }
    if (-not $os.Count -and -not @($yify).Count -and -not $tried.Count) { return @{ Status = 'failed'; Detail = "no subtitles found ($label)" } }
    $detail = "none of $($tried.Count) in sync: " + ($tried -join ' | ')
    if ($script:DlSubsOsRefused -and $os.Count) { $detail += '; OpenSubtitles skipped (download limit), run again later' }
    return @{ Status = 'failed'; Detail = $detail }
}

function Invoke-DlVideo {
    param([IO.FileInfo]$Video, [string]$Ffmpeg, [string]$Ffprobe)
    $info = Get-DlVideoInfo -Path $Video.FullName -Ffprobe $Ffprobe
    if (-not $info -or $info.Duration -le 0) { return @{ Status = 'error'; Detail = 'ffprobe could not read the file' } }
    $target = Join-Path $Video.DirectoryName "$($Video.BaseName).$Language.srt"
    $embedded = @($info.Subtitles | Where-Object { -not $_.Forced -and $_.Language -in @($Language, $Language.Substring(0, 2)) })
    $sidecars = @(Get-DlSidecars -Video $Video -Duration $info.Duration)

    if (-not $Force -and $embedded.Count -and -not $sidecars.Count) { return @{ Status = 'has-subs'; Detail = "embedded $($embedded[0].Codec)" } }
    if (-not $Force -and $sidecars.Count -and -not $Check) { return @{ Status = 'has-subs'; Detail = $sidecars[0].File.Name } }

    $short = Get-DlSpeechWindows -Info $info -Ffmpeg $Ffmpeg
    if (-not $short) { return @{ Status = 'error'; Detail = 'no usable audio' } }

    $audio = [pscustomobject]@{ Info = $info; Ffmpeg = $Ffmpeg; Short = $short; Long = $null }

    if ($Check -and -not $Force -and $sidecars.Count) {
        $notes = New-Object System.Collections.Generic.List[string]
        $bad = 0
        foreach ($s in $sidecars) {
            $sync = Measure-DlSubtitleSyncAuto -Cues $s.Cues -Audio $audio
            $summary = Format-DlSyncSummary $sync
            if ($sync.InSync) { $notes.Add("$($s.File.Name) in sync ($summary)"); continue }
            if ($sync.Ok) {
                if ($DryRun) { $notes.Add("$($s.File.Name) would be retimed ($summary)"); continue }
                Write-DlSubtitleFile -Target $s.File.FullName -Cues $s.Cues -Sync $sync -KeepOriginal
                $notes.Add("$($s.File.Name) retimed ($summary)")
                continue
            }
            $bad++
            $notes.Add("$($s.File.Name) unverified ($summary)")
        }
        if (-not $bad) {
            $status = if ($DryRun -and $notes -match 'would be retimed') { 'dry-run' } elseif ($notes -match 'retimed') { 'retimed' } else { 'in-sync' }
            return @{ Status = $status; Detail = ($notes -join ' | ') }
        }
        if ($embedded.Count) { return @{ Status = 'has-subs'; Detail = "embedded $($embedded[0].Codec); " + ($notes -join ' | ') } }
        Write-Log "  existing subtitle unverified, fetching a replacement" 'WARN'
    }
    return Add-DlSubtitle -Video $Video -Info $info -Audio $audio -Target $target
}

# --- main -------------------------------------------------------------------------------

$ffmpeg = Find-DlFfmpegTool ffmpeg
$ffprobe = Find-DlFfmpegTool ffprobe
if (-not $ffmpeg -or -not $ffprobe) {
    Write-Log 'ffmpeg and ffprobe are needed to check subtitle timing. Install ffmpeg and put it on PATH.' 'ERROR'
    exit 2
}
if (-not (Test-Path -LiteralPath $Path)) { Write-Log "Not found: $Path" 'ERROR'; exit 2 }

$videos = @(Get-DlVideos $Path)
if ($script:DlSubsOsRefused) {
    $until = (Get-Item -LiteralPath $script:DlSubsLimitFile).LastWriteTime.AddHours(24)
    Write-Log "OpenSubtitles download limit still in effect (until $($until.ToString('yyyy-MM-dd HH:mm'))): using YIFY Subtitles only" 'WARN'
}
if ($ImdbId -and $videos.Count -gt 1) { Write-Log '-ImdbId only makes sense for a single video.' 'ERROR'; exit 2 }
Write-Log "$($videos.Count) video(s) under $Path"

$results = New-Object System.Collections.Generic.List[object]
$n = 0
foreach ($v in $videos) {
    $n++
    Write-Log "[$n/$($videos.Count)] $($v.Name)"
    try {
        $r = Invoke-DlVideo -Video $v -Ffmpeg $ffmpeg -Ffprobe $ffprobe
    } catch {
        $r = @{ Status = 'error'; Detail = $_.Exception.Message }
    }
    $level = switch ($r.Status) { 'added' { 'SUCCESS' } 'retimed' { 'SUCCESS' } 'failed' { 'WARN' } 'error' { 'ERROR' } default { 'INFO' } }
    Write-Log "  $($r.Status): $($r.Detail)" $level
    $results.Add([pscustomobject]@{ Video = $v.FullName; Status = $r.Status; Detail = $r.Detail; Subtitle = $r.Subtitle })
}

if ($Json) {
    $results | ConvertTo-Json -Depth 3
} else {
    Write-Host ''
    if ($script:DlSubsOsRefused -and @($results | Where-Object Status -eq 'failed').Count) { Write-Log 'OpenSubtitles hit its download limit: run again in about 24 hours for the films that failed.' 'WARN' }
    $results | Group-Object Status | Sort-Object Name | ForEach-Object { Write-Host ("{0,-9} {1}" -f $_.Name, $_.Count) }
}
if (@($results | Where-Object { $_.Status -in 'failed', 'error' }).Count) { exit 1 }
exit 0
