# Measuring and fixing subtitle timing against a video's own audio. The signal work is in
# SubSync.cs, compiled on first use; this file reads the video, picks the audio windows and
# judges the result.

$script:SUBS_ENGINE_SOURCE = Join-Path $PSScriptRoot 'SubSync.cs'
$script:SUBS_ENGINE_TYPE = 'DlSubs.Aligner'

# Frame-rate mismatches a subtitle can carry: PAL speed-up and the 24/23.976 pull-down.
$script:SUBS_SCALES = @(1.0, (25 / 23.976), (23.976 / 25), (24 / 23.976), (23.976 / 24), (25 / 24), (24 / 25))

# The verdict thresholds, tuned on real films: a right subtitle scores z 8-12 with every
# window agreeing; a wrong film's subtitle scores z 3-5 with almost none. Hand-timed subtitles
# wander up to about 0.35 s from section to section, which still reads as in sync.
$script:SUBS_MIN_Z = 7.0
$script:SUBS_SUPPORT_SHARE = 0.75
$script:SUBS_MAX_RESIDUAL = 0.4
$script:SUBS_RETRY_Z = 5.0
$script:SUBS_LONG_WINDOW_SECONDS = 600

function Initialize-SubsEngine {
    # Compiles SubSync.cs once per process, the first time a video's audio is read; importing the
    # module (every dl command does) never pays for it.
    [CmdletBinding()]
    param()

    if (-not ($script:SUBS_ENGINE_TYPE -as [type])) {
        Add-Type -Path $script:SUBS_ENGINE_SOURCE
    }
}

function Get-SubsProperty {
    # A property of parsed JSON, or the default when it is missing (strict mode throws on a missing one).
    [CmdletBinding()]
    param($Object, [Parameter(Mandatory)][string]$Name, $Default = $null)

    if ($null -eq $Object) {
        return $Default
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }
    return $Default
}

function Get-SubsVideoInfo {
    <#
    .SYNOPSIS
    What ffprobe reports about a video: Duration, Fps, the Audio streams and the Subtitles streams; $null when it cannot read the file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Ffprobe
    )

    $entries = 'stream=index,codec_type,codec_name,channels,channel_layout,r_frame_rate:stream_tags=language,title:stream_disposition=forced:format=duration'
    $run = Invoke-DlNativeTool -Path $Ffprobe -ArgumentList @('-v', 'quiet', '-show_entries', $entries, '-of', 'json', '--', $Path)
    if ($run.ExitCode -ne 0 -or -not $run.StdOut) {
        return $null
    }
    $json = $run.StdOut | ConvertFrom-Json
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $duration = 0.0
    [void][double]::TryParse([string](Get-SubsProperty (Get-SubsProperty $json 'format') 'duration' ''), [System.Globalization.NumberStyles]::Float, $invariant, [ref]$duration)
    $streams = @(Get-SubsProperty $json 'streams' @())
    $video = @($streams | Where-Object { (Get-SubsProperty $_ 'codec_type') -eq 'video' }) | Select-Object -First 1
    $fps = 0.0
    $rate = [string](Get-SubsProperty $video 'r_frame_rate' '')
    if ($rate -match '^(\d+)/(\d+)$' -and [double]$Matches[2] -gt 0) {
        $fps = [double]$Matches[1] / [double]$Matches[2]
    }
    return [pscustomobject]@{
        Path      = $Path
        Duration  = $duration
        Fps       = $fps
        Audio     = @($streams | Where-Object { (Get-SubsProperty $_ 'codec_type') -eq 'audio' })
        Subtitles = @($streams | Where-Object { (Get-SubsProperty $_ 'codec_type') -eq 'subtitle' } | ForEach-Object {
                [pscustomobject]@{
                    Language = [string](Get-SubsProperty (Get-SubsProperty $_ 'tags') 'language' '')
                    Codec    = [string](Get-SubsProperty $_ 'codec_name' '')
                    Forced   = ((Get-SubsProperty (Get-SubsProperty $_ 'disposition') 'forced' 0) -eq 1)
                }
            })
    }
}

function Get-SubsCentreFilter {
    # Centre in c0 and the sides in c1, whatever the source layout.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$AudioStream)

    $layout = [string](Get-SubsProperty $AudioStream 'channel_layout' '')
    $channels = [int](Get-SubsProperty $AudioStream 'channels' 0)
    $pan = if ($layout -match '5\.1|6\.1|7\.1') { 'pan=stereo|c0=FC|c1=0.5*FL+0.5*FR' }
    elseif ($channels -ge 2) { 'pan=stereo|c0=0.5*c0+0.5*c1|c1=0.5*c0-0.5*c1' }
    else { 'pan=stereo|c0=c0|c1=0*c0' }
    return "$pan,highpass=f=200,lowpass=f=3500"
}

function Read-SubsAudioLevel {
    # The level of each 10 ms frame of one stretch of the first audio stream; SubSync.cs runs ffmpeg for it.
    [CmdletBinding()]
    [OutputType([float[]])]
    param(
        [Parameter(Mandatory)][string]$Ffmpeg,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Filter,
        [Parameter(Mandatory)][double]$Start,
        [Parameter(Mandatory)][double]$Length
    )

    return , [DlSubs.AudioReader]::ReadLevels($Ffmpeg, $Path, 0, $Filter, $Start, $Length, 8000, 0.01)
}

function Get-SubsSpeechWindow {
    <#
    .SYNOPSIS
    Speech scores for a handful of windows spread over the film, skipping the opening and the end credits; $null when there is no audio or the film is under two minutes.
    .DESCRIPTION
    Decoding only these windows reads about a quarter of the file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Info,
        [Parameter(Mandatory)][string]$Ffmpeg,
        [int]$Count = 8,
        [double]$Length = 180
    )

    if (@($Info.Audio).Count -eq 0 -or $Info.Duration -lt 120) {
        return $null
    }
    Initialize-SubsEngine
    $first = [Math]::Max(20, 0.05 * $Info.Duration)
    $span = 0.88 * $Info.Duration - $first
    $Length = [Math]::Min($Length, $span / $Count)
    $filter = Get-SubsCentreFilter -AudioStream $Info.Audio[0]
    $starts = New-Object double[] $Count
    $scores = New-Object 'double[][]' $Count
    for ($index = 0; $index -lt $Count; $index++) {
        $starts[$index] = $first + ($span - $Length) * $index / ($Count - 1)
        $levels = Read-SubsAudioLevel -Ffmpeg $Ffmpeg -Path $Info.Path -Filter $filter -Start $starts[$index] -Length $Length
        $scores[$index] = [DlSubs.Aligner]::SpeechScore($levels)
    }
    return [pscustomobject]@{ Starts = $starts; Scores = $scores; Step = 0.01 }
}

function Measure-SubsSync {
    <#
    .SYNOPSIS
    Aligns cues against the speech windows and decides whether the result is trustworthy: Ok, Scale, Offset, Z, Support, Informative, Residual, InSync.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Cue,
        [Parameter(Mandatory)]$Window,
        [double]$MaxOffset = 150
    )

    Initialize-SubsEngine
    $cueStart = [double[]]@($Cue | ForEach-Object { $_.Start })
    $cueEnd = [double[]]@($Cue | ForEach-Object { $_.End })
    $result = [DlSubs.Aligner]::Align($cueStart, $cueEnd, $Window.Scores, $Window.Starts, $Window.Step,
        [double[]]$script:SUBS_SCALES, $MaxOffset, 0.3, 3.0, 0.08)
    $supporting = @($result.Windows | Where-Object { $_.Supports })
    $needed = [Math]::Max(4, [Math]::Ceiling($script:SUBS_SUPPORT_SHARE * $result.Informative))
    $first = $Window.Starts[0]
    $last = $Window.Starts[-1]
    # Support must reach both ends of the film, or a cut halfway through would slip past.
    $spans = $supporting.Count -gt 0 -and
        ($supporting[0].Start -le $first + 0.4 * ($last - $first)) -and
        ($supporting[-1].Start -ge $first + 0.6 * ($last - $first))
    $ok = $result.Z -ge $script:SUBS_MIN_Z -and $supporting.Count -ge $needed -and $spans -and
        $result.MaxResidual -le $script:SUBS_MAX_RESIDUAL
    return [pscustomobject]@{
        Ok          = [bool]$ok
        Scale       = $result.Scale
        Offset      = $result.Offset
        Z           = [Math]::Round($result.Z, 1)
        Support     = $supporting.Count
        Informative = $result.Informative
        Residual    = [Math]::Round($result.MaxResidual, 3)
        # Already right: no meaningful shift or stretch needed.
        InSync      = [bool]($ok -and [Math]::Abs($result.Offset) -le 0.25 -and [Math]::Abs($result.Scale - 1) -le 0.0003)
    }
}

function Measure-SubsSyncAuto {
    <#
    .SYNOPSIS
    Measure-SubsSync on the short windows, and on 10-minute windows (decoded once per video) when a strong match lacks support.
    .DESCRIPTION
    Films with little clear dialogue (engines, music) can show a strong overall match that too few
    3-minute windows confirm on their own; 10-minute windows then settle it, under the same
    verdict. A wrong film's subtitle seldom scores even SUBS_RETRY_Z, so it rarely costs the decode.
    -Audio is @{ Info; Ffmpeg; Short; Long }; Long is filled in on first need.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Cue,
        [Parameter(Mandatory)]$Audio
    )

    $short = Measure-SubsSync -Cue $Cue -Window $Audio.Short
    if ($short.Ok -or $short.Z -lt $script:SUBS_RETRY_Z) {
        return $short
    }
    if (-not $Audio.Long) {
        $Audio.Long = Get-SubsSpeechWindow -Info $Audio.Info -Ffmpeg $Audio.Ffmpeg -Length $script:SUBS_LONG_WINDOW_SECONDS
    }
    if (-not $Audio.Long) {
        return $short
    }
    return Measure-SubsSync -Cue $Cue -Window $Audio.Long
}

function Format-SubsSyncSummary {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Sync)

    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $speed = if ([Math]::Abs($Sync.Scale - 1) -gt 0.0003) { [string]::Format($invariant, ', speed x{0:0.####}', $Sync.Scale) } else { '' }
    return [string]::Format($invariant, '{0:+0.00;-0.00}s{1}, z {2}, {3}/{4} windows', $Sync.Offset, $speed, $Sync.Z, $Sync.Support, $Sync.Informative)
}
