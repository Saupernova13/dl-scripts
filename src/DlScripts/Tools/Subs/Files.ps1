# The files dl subs works on: the videos under a path, the subtitle files beside a video, and
# writing a subtitle with its timing corrected.

$script:SUBS_VIDEO_EXTENSIONS = @('.mkv', '.mp4', '.m4v', '.avi', '.mov', '.wmv', '.ts', '.webm')
$script:SUBS_SUBTITLE_EXTENSIONS = @('.srt', '.ass', '.ssa', '.vtt')
$script:SUBS_MIN_VIDEO_BYTES = 50MB
$script:SUBS_MIN_SIDECAR_CUES = 40
$script:SUBS_MIN_ENGLISH_SCORE = 0.15

function Test-SubsVideoFile {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.IO.FileInfo]$File)

    return ($script:SUBS_VIDEO_EXTENSIONS -contains $File.Extension.ToLowerInvariant()) -and $File.Length -gt $script:SUBS_MIN_VIDEO_BYTES
}

function Get-SubsVideo {
    <#
    .SYNOPSIS
    The video file, or every video over 50 MB under the folder (samples left out), sorted by path.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $item = Get-Item -LiteralPath $Root
    if (-not $item.PSIsContainer) {
        return @($item)
    }
    return @(Get-ChildItem -LiteralPath $Root -Recurse -File |
            Where-Object { (Test-SubsVideoFile -File $_) -and $_.BaseName -notmatch '(?i)\bsample\b' } |
            Sort-Object -Property FullName)
}

function Get-SubsSidecar {
    <#
    .SYNOPSIS
    The subtitle files named after a video that hold real dialogue in the wanted language, as File and Cues; a release group's advert file does not count.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.FileInfo]$Video,
        [Parameter(Mandatory)][double]$Duration,
        [Parameter(Mandatory)][string]$Language
    )

    $directory = $Video.Directory
    # Shorts have few lines: 20 is enough for a six-minute film.
    $minCues = [Math]::Min($script:SUBS_MIN_SIDECAR_CUES, $Duration / 20)
    $tag = "(?i)(^|[._ -])($Language|$($Language.Substring(0, 2))|english)([._ -]|$)"
    foreach ($file in $directory.GetFiles()) {
        if ($script:SUBS_SUBTITLE_EXTENSIONS -notcontains $file.Extension.ToLowerInvariant()) { continue }
        # Jellyfin only lists a subtitle whose name starts with the video's.
        if (-not $file.Name.StartsWith($Video.BaseName, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $text = ConvertFrom-DlSubtitleBytes -Bytes ([System.IO.File]::ReadAllBytes($file.FullName))
        $cues = @(Get-DlCleanCues -Cues @(ConvertFrom-DlSubtitle -Text $text))
        if ($cues.Count -lt $minCues -or $cues[-1].End -lt 0.5 * $Duration) { continue }
        $tagged = $file.BaseName.Substring($Video.BaseName.Length) -match $tag
        if (-not $tagged -and ($Language -ne 'eng' -or (Get-DlEnglishScore -Text (($cues | ForEach-Object { $_.Text }) -join ' ')) -lt $script:SUBS_MIN_ENGLISH_SCORE)) { continue }
        [pscustomobject]@{ File = $file; Cues = $cues }
    }
}

function Write-SubsFile {
    <#
    .SYNOPSIS
    Writes cues as a UTF-8 .srt with the sync's scale and offset applied; -KeepOriginal first copies an existing file to <name>.orig.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][object[]]$Cue,
        [Parameter(Mandatory)]$Sync,
        [switch]$KeepOriginal
    )

    if ($KeepOriginal -and (Test-Path -LiteralPath $Target) -and -not (Test-Path -LiteralPath "$Target.orig")) {
        Copy-Item -LiteralPath $Target -Destination "$Target.orig"
    }
    Write-DlTextFile -Path $Target -Content (ConvertTo-DlSrt -Cues $Cue -Scale $Sync.Scale -Offset $Sync.Offset)
}
