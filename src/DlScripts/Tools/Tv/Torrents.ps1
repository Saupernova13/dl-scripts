# What the tv tool makes of Pirate Bay rows: the safety filter, the score, what kind of pack a name
# is, and the candidate list in a deterministic order (ADR 0012).

$script:TV_BLOCKED_PATTERNS = @(
    '\.exe\b', '\.msi\b', '\.bat\b', '\.cmd\b', '\.ps1\b', '\.vbs\b',
    '\.js\b', '\.jar\b', '\.py\b', '\.sh\b', '\.dll\b', '\.scr\b',
    '\.pif\b', '\.hta\b', '\.wsf\b', '\.com\b',
    '\.rar\b', '\.zip\b', '\.7z\b', '\.tar\b', '\.gz\b',
    '\.bz2\b', '\.xz\b', '\.zst\b', '\.cab\b',
    '\bPC[\s\-]?Game\b', '\bXbox\b', '\bPlayStation\b', '\bPS[2345]\b',
    '\bNintendo\b', '\bNSW\b', '\bSteam\b', '\bGOG\b', '\bCODEX\b',
    '\bFitGirl\b', '\bElamigos\b', '\bEMPRESS\b', '\bDARKSIDERS\b',
    '\bSKIDROW\b', '\bRELOADED\b', '\bRG[\s\-]Mechanics\b',
    '\bPortable\b', '\bKeygen\b', '\bActivator\b', '\bCracked\b',
    '\bNulled\b', '\bSerial[\s\-]?Key\b', '\bLicense[\s\-]?Key\b',
    '\bFull[\s\-]?Version\b', '\bSetup\.\w', '\bInstaller\b',
    '\bv\d+\.\d+\.\d+\b',
    '\bebook\b', '\bepub\b', '\.pdf\b', '\baudiobook\b',
    '\bmobi\b', '\bazw3\b', '\bcomic\b', '\bManga\b'
)
$script:TV_COMPLETE_SERIES_PATTERN = '(Complete[\s\.\-]+Series|Complete[\s\.\-]+Collection|All[\s\.\-]+Seasons)'
# A range of seasons: "Season 1-5", "Seasons 1 to 7", "S01-S07", "S01-07", "Season 1 & 2". Numbers are 1-2 digits, so "Season 1 1080p" is no range.
# "Season 2 - 05" and "S2 - 05" are episode names: a spaced dash before a bare number counts only for "Season 1 - 5".
$script:TV_SEASON_RANGE_PATTERN = '\b(?!S(?:eason[\s\.]+)?(?:(?:[2-9]|\d\d)[\s\.]+-[\s\.]+\d|1[\s\.]+-[\s\.]+0))(?:Seasons?[\s\.]*\d{1,2}|S\d{1,2})[\s\.]*(?:-|to|thru|&)[\s\.]*(?:Seasons?[\s\.]*|S)?\d{1,2}\b'
# Score cuts for a pack of another show: it must lose to a pack of the right show, while a name that only
# has extra words ("Marvels Daredevil" for "Daredevil") still beats single episodes.
$script:TV_PENALTY_LONGER_NAME = 1000
$script:TV_PENALTY_OTHER_SHOW = 2000

function Test-TvTorrentSafe {
    # False when the name carries an executable or archive extension, or looks like a game, software or a book.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)

    foreach ($pattern in $script:TV_BLOCKED_PATTERNS) {
        if ($Name -imatch $pattern) {
            Write-DlLog -Level DEBUG -Message "Rejected (matches '$pattern'): $Name"
            return $false
        }
    }
    return $true
}

function Get-TvTorrentKind {
    # 'complete-series', 'multi-season', 'season-pack', 'episode' or '' for a name that says nothing.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)

    if ($Name -imatch $script:TV_COMPLETE_SERIES_PATTERN) {
        return 'complete-series'
    }
    if ($Name -imatch $script:TV_SEASON_RANGE_PATTERN) {
        return 'multi-season'
    }
    if ($Name -imatch 'S\d{2}E\d{2}') {
        return 'episode'
    }
    if ($Name -imatch '(S\d{2}|Season[\s\.\-]+\d+)') {
        return 'season-pack'
    }
    return ''
}

function Get-TvTorrentScore {
    <#
    .SYNOPSIS
    Scores a torrent: its seeders, plus packs, minus single episodes, plus resolution and source.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Name,
        [Parameter(Mandatory)][int]$Seeders
    )

    $score = $Seeders
    $hasEpisode = $Name -imatch 'S\d{2}E\d{2}'
    $hasSeason = $Name -imatch '(S\d{2}|Season[\s\.\-]+\d+)'
    if ($Name -imatch $script:TV_COMPLETE_SERIES_PATTERN -or $Name -imatch $script:TV_SEASON_RANGE_PATTERN) {
        $score += 2000
    } elseif ($Name -imatch '(Complete[\s\.\-]+Season|Season[\s\.\-]+\d+[\s\.\-]+Complete|S\d{2}[\s\.\-]+Complete)') {
        $score += 1800
    } elseif ($hasSeason -and -not $hasEpisode) {
        $score += 1500
    } elseif ($hasEpisode) {
        $score -= 800
    }
    if ($Name -imatch '2160p|4K\b') {
        $score += 300
    } elseif ($Name -imatch '1080p') {
        $score += 200
    } elseif ($Name -imatch '720p') {
        $score += 100
    }
    if ($Name -imatch 'BluRay|Blu[\s\-]Ray|BDRip') {
        $score += 150
    } elseif ($Name -imatch 'WEB[\s\-]?DL') {
        $score += 120
    } elseif ($Name -imatch 'WEBRip|AMZN|DSNP|NF\b|HULU|HBO\b') {
        $score += 80
    }
    return $score
}

function Get-TvTorrentCandidate {
    <#
    .SYNOPSIS
    Filters the safe rows, scores them and returns the best -Max first; ties keep the API's order so --pick numbers stay stable.
    .DESCRIPTION
    Match is the show-name match with -Query (Get-TvTitleMatch); a worse match lowers the score.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Row,
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][int]$Max
    )

    $order = 0
    $candidates = @(foreach ($row in $Row) {
        $order++
        if ($row.Name.Trim().Length -lt 3 -or -not (Test-TvTorrentSafe -Name $row.Name)) {
            continue
        }
        $match = Get-TvTitleMatch -TorrentName $row.Name -Query $Query
        $score = Get-TvTorrentScore -Name $row.Name -Seeders ([int]$row.Seeders)
        if ($match -eq 1) { $score -= $script:TV_PENALTY_LONGER_NAME } elseif ($match -eq 0) { $score -= $script:TV_PENALTY_OTHER_SHOW }
        [pscustomobject]@{
            Order    = $order
            Name     = $row.Name
            Magnet   = $row.Magnet
            Seeders  = [int]$row.Seeders
            Size     = Format-DlBytes -Bytes $row.SizeBytes
            Score    = $score
            Kind     = Get-TvTorrentKind -Name $row.Name
            Match    = $match
        }
    })
    return @($candidates | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Order' } |
            Select-Object -First $Max)
}
