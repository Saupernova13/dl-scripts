# Which GetComics results are the comic the user asked for, best first, and which posts make up
# a whole series (ADR 0012: the same query ranks the same way every time).

$script:COMIC_SCORE_SERIES = 100
$script:COMIC_SCORE_COLLECTED = 50
$script:COMIC_SCORE_FAN_MADE = -200
$script:COMIC_COLLECTED_WORDS = '\b(Complete|Collection|Omnibus|Compendium|Absolute|Deluxe|TPB|Library Edition)\b'
$script:COMIC_RANGE_PATTERN = '(#|Vol\.?|Book)\s*\d+\s*-\s*\d+'

function Get-ComicSeriesName {
    <#
    .SYNOPSIS
    The series part of a post title: "Batman - Hush #23 - 29 (2024)" gives "Batman - Hush".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Title)

    $cut = [regex]::Match($Title, '#|\sVol[. ]|\sBook\s+\d|\s\(', 'IgnoreCase')
    $name = if ($cut.Success) { $Title.Substring(0, $cut.Index) } else { $Title }
    return (($name.Trim() -replace '\s*-\s*$', '').Trim())
}

function Get-ComicScore {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Series,
        [Parameter(Mandatory)][string]$QueryKey
    )

    $score = 0
    if ((ConvertTo-DlMatchKey -Text $Series) -eq $QueryKey) { $score += $script:COMIC_SCORE_SERIES }
    if ($Title -match $script:COMIC_COLLECTED_WORDS -or $Title -match $script:COMIC_RANGE_PATTERN) { $score += $script:COMIC_SCORE_COLLECTED }
    if ($Title -match '(?i)Fan-Made') { $score += $script:COMIC_SCORE_FAN_MADE }
    return $score
}

function Select-ComicCandidate {
    <#
    .SYNOPSIS
    Ranks search results whose title holds every query word: score, then search position.
    .DESCRIPTION
    +100 when the series name equals the query, +50 for a collected edition or an issue range,
    -200 for Fan-Made. Ties go to the earlier result. Returns Score, Position, Title, Url, Series.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory)][string]$Query
    )

    $queryKey = ConvertTo-DlMatchKey -Text $Query
    if (-not $queryKey) {
        return @()
    }
    $words = @($queryKey -split ' ')
    $position = 0
    $candidates = foreach ($result in $Results) {
        $position++
        $key = ' ' + (ConvertTo-DlMatchKey -Text $result.Title) + ' '
        if (@($words | Where-Object { $key.Contains(" $_ ") }).Count -ne $words.Count) {
            continue
        }
        $series = Get-ComicSeriesName -Title $result.Title
        [pscustomobject]@{
            Score    = Get-ComicScore -Title $result.Title -Series $series -QueryKey $queryKey
            Position = $position
            Title    = $result.Title
            Url      = $result.Url
            Series   = $series
        }
    }
    return @($candidates | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Position'; Descending = $false })
}

function Select-ComicSeriesPost {
    <#
    .SYNOPSIS
    The search results that belong to -Series, oldest first (the site lists newest first).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory)][string]$Series
    )

    $key = ConvertTo-DlMatchKey -Text $Series
    $same = @($Results | Where-Object { (ConvertTo-DlMatchKey -Text (Get-ComicSeriesName -Title $_.Title)) -eq $key })
    [array]::Reverse($same)
    return $same
}
