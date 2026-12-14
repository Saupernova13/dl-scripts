# Measuring and fixing subtitle timing against a video's own audio. The signal work is in
# SubSync.cs; this file finds ffmpeg, picks the audio windows and judges the result.

if (-not ('DlSubs.Aligner' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'SubSync.cs')
}

# Frame-rate mismatches a subtitle can carry: PAL speed-up and the 24/23.976 pull-down.
$script:DlSubsScales = @(1.0, (25 / 23.976), (23.976 / 25), (24 / 23.976), (23.976 / 24), (25 / 24), (24 / 25))

# The verdict thresholds, tuned on real films: a right subtitle scores z 8-12 with every
# window agreeing; a wrong film's subtitle scores z 3-5 with almost none. Hand-timed subtitles
# wander up to about 0.35 s from section to section, which still reads as in sync.
$script:DlSubsMinZ = 7.0
$script:DlSubsSupportShare = 0.75
$script:DlSubsMaxResidual = 0.4
$script:DlSubsRetryZ = 5.0
$script:DlSubsLongWindow = 600

function Find-DlFfmpegTool {
    param([Parameter(Mandatory)][ValidateSet('ffmpeg', 'ffprobe')][string]$Name)
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    # Jellyfin ships both on Windows.
    if ($env:ProgramFiles) {
        $jf = Join-Path $env:ProgramFiles "Jellyfin\Server\$Name.exe"
        if (Test-Path -LiteralPath $jf) { return $jf }
    }
    return $null
}

function Get-DlVideoInfo {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Ffprobe)
    # 5.1 turns any stderr line into a terminating error under Stop, even with 2>$null.
    $ErrorActionPreference = 'Continue'
    $json = & $Ffprobe -v quiet -show_entries 'stream=index,codec_type,codec_name,channels,channel_layout,r_frame_rate:stream_tags=language,title:stream_disposition=forced:format=duration' -of json -- $Path 2>$null
    if (-not $json) { return $null }
    $j = ($json -join "`n") | ConvertFrom-Json
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $duration = 0.0
    [void][double]::TryParse([string]$j.format.duration, [Globalization.NumberStyles]::Float, $inv, [ref]$duration)
    $video = @($j.streams | Where-Object codec_type -eq 'video') | Select-Object -First 1
    $fps = 0.0
    if ($video -and $video.r_frame_rate -match '^(\d+)/(\d+)$' -and [double]$Matches[2] -gt 0) { $fps = [double]$Matches[1] / [double]$Matches[2] }
    [pscustomobject]@{
        Path      = $Path
        Duration  = $duration
        Fps       = $fps
        Audio     = @($j.streams | Where-Object codec_type -eq 'audio')
        Subtitles = @($j.streams | Where-Object codec_type -eq 'subtitle' | ForEach-Object {
            [pscustomobject]@{ Language = "$($_.tags.language)"; Codec = $_.codec_name; Forced = ($_.disposition.forced -eq 1) }
        })
    }
}

# Centre in c0 and the sides in c1, whatever the source layout.
function Get-DlCentreFilter {
    param([object]$AudioStream)
    $layout = "$($AudioStream.channel_layout)"
    $pan = if ($layout -match '5\.1|6\.1|7\.1') { 'pan=stereo|c0=FC|c1=0.5*FL+0.5*FR' }
           elseif ([int]$AudioStream.channels -ge 2) { 'pan=stereo|c0=0.5*c0+0.5*c1|c1=0.5*c0-0.5*c1' }
           else { 'pan=stereo|c0=c0|c1=0*c0' }
    return "$pan,highpass=f=200,lowpass=f=3500"
}

# Speech scores for a handful of windows spread over the film, skipping the opening and
# the end credits. Decoding only these windows reads about a quarter of the file.
function Get-DlSpeechWindows {
    param(
        [Parameter(Mandatory)][object]$Info,
        [Parameter(Mandatory)][string]$Ffmpeg,
        [int]$Count = 8,
        [double]$Length = 180
    )
    if (-not $Info.Audio -or $Info.Duration -lt 120) { return $null }
    $first = [math]::Max(20, 0.05 * $Info.Duration)
    $span = 0.88 * $Info.Duration - $first
    $Length = [math]::Min($Length, $span / $Count)
    $filter = Get-DlCentreFilter $Info.Audio[0]
    $starts = New-Object double[] $Count
    $scores = New-Object 'double[][]' $Count
    for ($i = 0; $i -lt $Count; $i++) {
        $starts[$i] = $first + ($span - $Length) * $i / ($Count - 1)
        $levels = [DlSubs.AudioReader]::ReadLevels($Ffmpeg, $Info.Path, 0, $filter, $starts[$i], $Length, 8000, 0.01)
        $scores[$i] = [DlSubs.Aligner]::SpeechScore($levels)
    }
    [pscustomobject]@{ Starts = $starts; Scores = $scores; Step = 0.01 }
}

# Aligns cues against the windows and decides whether the result is trustworthy.
function Measure-DlSubtitleSync {
    param(
        [Parameter(Mandatory)][object[]]$Cues,
        [Parameter(Mandatory)][object]$Windows,
        [double]$MaxOffset = 150
    )
    $cs = [double[]]@($Cues | ForEach-Object Start)
    $ce = [double[]]@($Cues | ForEach-Object End)
    $r = [DlSubs.Aligner]::Align($cs, $ce, $Windows.Scores, $Windows.Starts, $Windows.Step,
        [double[]]$script:DlSubsScales, $MaxOffset, 0.3, 3.0, 0.08)
    $supporting = @($r.Windows | Where-Object Supports)
    $needed = [math]::Max(4, [math]::Ceiling($script:DlSubsSupportShare * $r.Informative))
    $first = $Windows.Starts[0]; $last = $Windows.Starts[-1]
    # Support must reach both ends of the film, or a cut halfway through would slip past.
    $spans = $supporting.Count -and
             ($supporting[0].Start -le $first + 0.4 * ($last - $first)) -and
             ($supporting[-1].Start -ge $first + 0.6 * ($last - $first))
    $ok = $r.Z -ge $script:DlSubsMinZ -and $supporting.Count -ge $needed -and $spans -and
          $r.MaxResidual -le $script:DlSubsMaxResidual
    [pscustomobject]@{
        Ok          = [bool]$ok
        Scale       = $r.Scale
        Offset      = $r.Offset
        Z           = [math]::Round($r.Z, 1)
        Support     = $supporting.Count
        Informative = $r.Informative
        Residual    = [math]::Round($r.MaxResidual, 3)
        # Already right: no meaningful shift or stretch needed.
        InSync      = [bool]($ok -and [math]::Abs($r.Offset) -le 0.25 -and [math]::Abs($r.Scale - 1) -le 0.0003)
    }
}

# Films with little clear dialogue (engines, music) can show a strong overall match that too few
# 3-minute windows confirm on their own; 10-minute windows then settle it, under the same
# verdict. A wrong film's subtitle seldom scores even DlSubsRetryZ, so rarely costs the decode.
# $Audio: @{ Info; Ffmpeg; Short; Long = $null }; Long is decoded at most once per video.
function Measure-DlSubtitleSyncAuto {
    param([Parameter(Mandatory)][object[]]$Cues, [Parameter(Mandatory)][object]$Audio)
    $s = Measure-DlSubtitleSync -Cues $Cues -Windows $Audio.Short
    if ($s.Ok -or $s.Z -lt $script:DlSubsRetryZ) { return $s }
    if (-not $Audio.Long) {
        $Audio.Long = Get-DlSpeechWindows -Info $Audio.Info -Ffmpeg $Audio.Ffmpeg -Length $script:DlSubsLongWindow
    }
    if (-not $Audio.Long) { return $s }
    return Measure-DlSubtitleSync -Cues $Cues -Windows $Audio.Long
}

function Format-DlSyncSummary {
    param([object]$Sync)
    $speed = if ([math]::Abs($Sync.Scale - 1) -gt 0.0003) { [string]::Format([Globalization.CultureInfo]::InvariantCulture, ', speed x{0:0.####}', $Sync.Scale) } else { '' }
    [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:+0.00;-0.00}s{1}, z {2}, {3}/{4} windows',
        $Sync.Offset, $speed, $Sync.Z, $Sync.Support, $Sync.Informative)
}
