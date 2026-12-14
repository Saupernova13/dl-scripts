# What the anime tool makes of nyaa rows: what kind of release a title is, its score (seeders, batch,
# single episode, dual audio, preferred uploader) and the candidate list in a deterministic order (ADR 0012).

$script:ANIME_EPISODE_PATTERN = 'S\d{1,2}E\d{1,2}'
$script:ANIME_BATCH_PATTERN = 'Season\s+\d+|\d+-\d+|Batch|Complete|Series|\u5168\u96c6|\u6574\u5b63'
$script:ANIME_LOOSE_EPISODE_PATTERN = '\s-\s\d+\s|\sEP?\d+\s|\u7b2c\d+\u8a71|\s\d+\s\('
$script:ANIME_DUAL_AUDIO_PATTERN = 'dual[\s\-_]*audio'
$script:ANIME_BATCH_BONUS = 1000
$script:ANIME_EPISODE_PENALTY = 1000
$script:ANIME_DUAL_AUDIO_BONUS = 100
$script:ANIME_PREFERRED_BONUS = 200

function Get-AnimeUploader {
    # The leading "[Group]" of a release name, or 'Unknown'.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Title)

    $match = [regex]::Match($Title, '^\[([^\]]+)\]')
    if ($match.Success) {
        return $match.Groups[1].Value
    }
    return 'Unknown'
}

function Get-AnimeReleaseKind {
    # 'episode' (an SxxExx name, or a loose " - 05 " style one), 'batch' (a season or batch pack) or ''. SxxExx wins, then batch words, then the loose pattern.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Title)

    if ($Title -imatch $script:ANIME_EPISODE_PATTERN) { return 'episode' }
    if ($Title -imatch $script:ANIME_BATCH_PATTERN) { return 'batch' }
    if ($Title -imatch $script:ANIME_LOOSE_EPISODE_PATTERN) { return 'episode' }
    return ''
}

function Test-AnimePreferredUploader {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Uploader,
        [AllowEmptyCollection()][string[]]$Preferred = @()
    )

    foreach ($name in $Preferred) {
        if ($name -and $Uploader.IndexOf($name, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
    }
    return $false
}

function Get-AnimeScore {
    <#
    .SYNOPSIS
    Scores a release: its seeders, +1000 for a batch or season, -1000 for a single episode, +100 for dual audio, +200 for a preferred uploader.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Kind,
        [Parameter(Mandatory)][int]$Seeders,
        [Parameter(Mandatory)][bool]$DualAudio,
        [Parameter(Mandatory)][bool]$Preferred
    )

    $score = $Seeders
    if ($Kind -eq 'batch') { $score += $script:ANIME_BATCH_BONUS }
    if ($Kind -eq 'episode') { $score -= $script:ANIME_EPISODE_PENALTY }
    if ($DualAudio) { $score += $script:ANIME_DUAL_AUDIO_BONUS }
    if ($Preferred) { $score += $script:ANIME_PREFERRED_BONUS }
    return $score
}

function Get-AnimeCandidate {
    <#
    .SYNOPSIS
    Scores every nyaa row and returns the best -Max first; ties keep the API's order so --pick numbers stay stable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Row,
        [AllowEmptyCollection()][string[]]$Preferred = @(),
        [Parameter(Mandatory)][int]$Max
    )

    $order = 0
    $candidates = @(foreach ($row in $Row) {
        $order++
        $uploader = Get-AnimeUploader -Title $row.Title
        $kind = Get-AnimeReleaseKind -Title $row.Title
        $dual = [bool]($row.Title -imatch $script:ANIME_DUAL_AUDIO_PATTERN)
        $isPreferred = Test-AnimePreferredUploader -Uploader $uploader -Preferred $Preferred
        [pscustomobject]@{
            Order     = $order
            Name      = $row.Title
            Magnet    = $row.Magnet
            Uploader  = $uploader
            Seeders   = [int]$row.Seeders
            Size      = $row.Size
            Kind      = $kind
            DualAudio = $dual
            Preferred = $isPreferred
            Score     = Get-AnimeScore -Kind $kind -Seeders ([int]$row.Seeders) -DualAudio $dual -Preferred $isPreferred
        }
    })
    return @($candidates | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Order' } |
            Select-Object -First $Max)
}
