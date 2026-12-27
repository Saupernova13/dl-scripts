# Where tv files go: a torrent under <tv root>\<Show>\Season NN (a complete series in <Show>), a
# KissKH drama in <tv root>\<Title> with episode files named <Title> S01E<NN>.

function ConvertTo-TvFolderName {
    # Raw text to one folder-name component; $null when under 2 characters remain.
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = '')

    if (-not $Text) {
        return $null
    }
    $name = $Text -replace '[._]', ' '
    $name = $name -replace '[<>:"/\\|?*]', ''
    $name = $name -replace '\s+', ' '
    $name = $name.Trim(' ', '-', '[', ']', '(', ')', '{', '}')
    $name = $name.TrimEnd('.', ' ')
    if ($name -match '\([^)]*$') {
        $name += ')'
    }
    if ($name.Length -lt 2) {
        return $null
    }
    return $name
}

function Get-TvShowName {
    # The show in a torrent name: what comes before the season, episode, year, "Complete" or resolution; a year is kept as "(YYYY)".
    [CmdletBinding()]
    param([AllowEmptyString()][string]$TorrentName = '')

    if (-not $TorrentName) {
        return $null
    }
    $text = $TorrentName -replace '[._]', ' '
    $pattern = '\bS\d{1,2}E\d{1,3}|\bS\d{1,2}\b|\bSeasons?[\s._-]*\d+|\bComplete\b|\b\d{3,4}p\b|\b(?:19|20)\d{2}\b'
    $match = [regex]::Match($text, $pattern, 'IgnoreCase')
    $year = $null
    if ($match.Success) {
        if ($match.Value -match '^(19|20)\d{2}$') {
            $year = $match.Value
        }
        $text = $text.Substring(0, $match.Index)
    }
    $name = ConvertTo-TvFolderName -Text $text
    if (-not $name) {
        return $null
    }
    if ($year) {
        return "$name ($year)"
    }
    return $name
}

function Get-TvSeasonNumber {
    # The one season a torrent name holds, or $null for ranges, complete series and names without a season.
    [CmdletBinding()]
    param([AllowEmptyString()][string]$TorrentName = '')

    if (-not $TorrentName) {
        return $null
    }
    $text = $TorrentName -replace '[._]', ' '
    if ($text -match '\bSeasons\b' -or $text -match $script:TV_SEASON_RANGE_PATTERN -or $text -match '\bComplete[\s-]*(Series|Collection)\b') {
        return $null
    }
    $seasons = @()
    foreach ($match in [regex]::Matches($text, '\bS(\d{1,2})(?!\d)|\bSeason[\s-]*(\d{1,2})(?!\d)', 'IgnoreCase')) {
        $seasons += [int]$(if ($match.Groups[1].Success) { $match.Groups[1].Value } else { $match.Groups[2].Value })
    }
    $seasons = @($seasons | Select-Object -Unique)
    if ($seasons.Count -ne 1) {
        return $null
    }
    return $seasons[0]
}

function Resolve-TvShowFolder {
    # An existing folder under -Root for the show (case, punctuation and a "(YYYY)" suffix ignored), else a new path; nothing is created.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Name
    )

    $key = ConvertTo-DlMatchKey -Text $Name -DropYear
    if ($key -and (Test-Path -LiteralPath $Root -PathType Container)) {
        $hit = Get-ChildItem -LiteralPath $Root -Directory | Sort-Object -Property Name |
            Where-Object { (ConvertTo-DlMatchKey -Text $_.Name -DropYear) -eq $key } | Select-Object -First 1
        if ($hit) {
            return $hit.FullName
        }
    }
    return (Join-Path $Root $Name)
}

function Get-TvSavePath {
    <#
    .SYNOPSIS
    Returns the folder a torrent is saved into: <Root>\<Show>\Season NN, or <Root>\<Show> for a complete series or a name without one season.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [AllowEmptyString()][string]$TorrentName = '',
        [string]$Fallback,
        [switch]$CompleteSeries
    )

    $show = Get-TvShowName -TorrentName $TorrentName
    if (-not $show) {
        $show = ConvertTo-TvFolderName -Text $Fallback
    }
    if (-not $show) {
        return $Root
    }
    $folder = Resolve-TvShowFolder -Root $Root -Name $show
    $season = if ($CompleteSeries) { $null } else { Get-TvSeasonNumber -TorrentName $TorrentName }
    if ($null -eq $season) {
        return $folder
    }
    return (Join-Path $folder ('Season {0:D2}' -f $season))
}

function Get-TvDramaFolder {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Title
    )

    return (Join-Path $Root (ConvertTo-DlSafeName -Text $Title))
}

function Get-TvEpisodeStem {
    # "<Title> S01E07": the shared start of an episode's video and subtitle file names.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][int]$Number
    )

    return ('{0} S01E{1:D2}' -f (ConvertTo-DlSafeName -Text $Title), $Number)
}

function Find-TvEpisodeFile {
    # The finished video of an episode (.mp4, else .ts) in -Folder, or $null.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Stem
    )

    foreach ($extension in @('mp4', 'ts')) {
        $path = Join-Path $Folder "$Stem.$extension"
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            return $path
        }
    }
    return $null
}
