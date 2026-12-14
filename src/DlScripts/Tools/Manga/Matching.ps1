# What counts as the series and the torrent the user asked for: the Weeb Central match rule, the shelf
# and mode decisions, and how nyaa.si rows are filtered, ranked and checked (ADR 0012: the same query
# ranks the same way every time).

$script:MANGA_NYAA_CATEGORY = '3_1'
$script:MANGA_NYAA_VERIFY_TOP = 3
$script:MANGA_LIST_MAX = 10
# Titles that name something other than manga volumes.
$script:MANGA_NYAA_REJECT_TITLE = '(?i)\b(?:light\s*novels?|novels?|audio\s*books?|LN|epub)\b'
$script:MANGA_NYAA_COMIC_EXTENSIONS = @('cbz', 'cbr', 'zip', '7z', 'rar', 'jpg', 'jpeg', 'png', 'webp')
$script:MANGA_NYAA_OTHER_EXTENSIONS = @('epub', 'mobi', 'azw3', 'pdf', 'mp3', 'm4b')
$script:MANGA_SCORE_PACK = 1000
$script:MANGA_SCORE_DIGITAL = 200

function Test-MangaTitleHasWords {
    # Every word of the query is a whole word of the title, compared by match key.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Title,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Query
    )

    $words = @((ConvertTo-DlMatchKey -Text $Query) -split ' ' | Where-Object { $_ })
    if ($words.Count -eq 0) {
        return $false
    }
    $padded = ' ' + (ConvertTo-DlMatchKey -Text $Title) + ' '
    return (@($words | Where-Object { $padded.Contains(" $_ ") }).Count -eq $words.Count)
}

function Select-MangaSeries {
    <#
    .SYNOPSIS
    Picks the Weeb Central result for a query: the exact title (by match key), else the first holding every query word, else $null.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Results = @(),
        [Parameter(Mandatory)][string]$Query
    )

    $key = ConvertTo-DlMatchKey -Text $Query
    if (-not $key) {
        return $null
    }
    foreach ($result in $Results) {
        if ((ConvertTo-DlMatchKey -Text $result.Title) -eq $key) {
            return $result
        }
    }
    foreach ($result in $Results) {
        if (Test-MangaTitleHasWords -Title $result.Title -Query $Query) {
            return $result
        }
    }
    return $null
}

function Get-MangaShelf {
    <#
    .SYNOPSIS
    The shelf folder name: --shelf wins, else the Weeb Central type (Manga, Manhwa, anything else is Webtoons), else Manga.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$Override,
        $Series
    )

    if ($Override) {
        switch ($Override) {
            'webtoons' { return 'Webtoons' }
            'manhwa' { return 'Manhwa' }
            default { return 'Manga' }
        }
    }
    if (-not $Series) {
        return 'Manga'
    }
    switch ($Series.Type) {
        'Manga' { return 'Manga' }
        'Manhwa' { return 'Manhwa' }
        default { return 'Webtoons' }
    }
}

function Get-MangaMode {
    <#
    .SYNOPSIS
    Decides chapters, torrent, none, need-weebcentral or need-nyaa.
    .DESCRIPTION
    -HasNyaa means a usable torrent pick exists (for the default choice it already met minSeeds).
    Off the Manga shelf a matched series downloads as chapters; otherwise a torrent is preferred.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [switch]$ForceChapters,
        [switch]$ForceVolumes,
        [Parameter(Mandatory)][string]$Shelf,
        [Parameter(Mandatory)][bool]$HasWeebCentral,
        [Parameter(Mandatory)][bool]$HasNyaa
    )

    if ($ForceChapters) { return $(if ($HasWeebCentral) { 'chapters' } else { 'need-weebcentral' }) }
    if ($ForceVolumes) { return $(if ($HasNyaa) { 'torrent' } else { 'need-nyaa' }) }
    if ($Shelf -ne 'Manga' -and $HasWeebCentral) { return 'chapters' }
    if ($HasNyaa) { return 'torrent' }
    if ($HasWeebCentral) { return 'chapters' }
    return 'none'
}

function Select-MangaChapter {
    <#
    .SYNOPSIS
    Applies --from and --to: a range keeps only numbered chapters inside it; with no range everything stays, specials too.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Chapters = @(),
        [Nullable[double]]$From = $null,
        [Nullable[double]]$To = $null
    )

    if ($null -eq $From -and $null -eq $To) {
        return @($Chapters)
    }
    return @($Chapters | Where-Object {
            -not $_.IsSpecial -and ($null -eq $From -or $_.Number -ge $From) -and ($null -eq $To -or $_.Number -le $To)
        })
}

function Test-MangaNyaaRelevant {
    # Every query word in the title, and nothing that says novel, audiobook or epub.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Query
    )

    if ($Title -match $script:MANGA_NYAA_REJECT_TITLE) {
        return $false
    }
    return (Test-MangaTitleHasWords -Title $Title -Query $Query)
}

function Get-MangaNyaaScore {
    <#
    .SYNOPSIS
    Seeders, plus 1000 for a volume-range pack or a Complete/Omnibus set, plus 200 for a (Digital) release.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][int]$Seeders
    )

    $score = $Seeders
    $volume = '(?:v(?:ol(?:ume)?s?)?[\s.]*)'
    if ($Title -match "(?i)\b${volume}\d+\s*-\s*${volume}?\d+" -or $Title -match '(?i)\b(?:Complete|Omnibus)\b') {
        $score += $script:MANGA_SCORE_PACK
    }
    if ($Title -match '(?i)\(Digital\)') {
        $score += $script:MANGA_SCORE_DIGITAL
    }
    return $score
}

function Test-MangaComicFile {
    <#
    .SYNOPSIS
    True when the file names are mostly comic content (archives or images) and not mostly ebooks or audio.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowEmptyCollection()][string[]]$Name = @())

    $names = @($Name)
    if ($names.Count -eq 0) {
        return $false
    }
    $extensions = @($names | ForEach-Object { [System.IO.Path]::GetExtension($_).TrimStart('.').ToLowerInvariant() })
    $comic = @($extensions | Where-Object { $script:MANGA_NYAA_COMIC_EXTENSIONS -contains $_ }).Count
    $other = @($extensions | Where-Object { $script:MANGA_NYAA_OTHER_EXTENSIONS -contains $_ }).Count
    return ($comic * 2 -ge $names.Count -and $other * 2 -lt $names.Count)
}

function Get-MangaNyaaCandidate {
    <#
    .SYNOPSIS
    The relevant nyaa.si rows for a query, best score first; the top few get their file list checked.
    .DESCRIPTION
    Each row gains Score and Verified: $true or $false once its file list was read, $null when it was
    not checked or the page could not be read.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Query)

    $rows = @(Search-Nyaa -Query $Query -Category $script:MANGA_NYAA_CATEGORY -Sort seeders |
            Where-Object { Test-MangaNyaaRelevant -Title $_.Title -Query $Query } |
            ForEach-Object {
                $_ | Add-Member -NotePropertyName Score -NotePropertyValue (Get-MangaNyaaScore -Title $_.Title -Seeders $_.Seeders) -Force -PassThru |
                    Add-Member -NotePropertyName Verified -NotePropertyValue $null -Force -PassThru
            } | Sort-Object -Property Score -Descending)
    foreach ($row in @($rows | Select-Object -First $script:MANGA_NYAA_VERIFY_TOP)) {
        try {
            $names = @(Get-NyaaFileList -Id $row.Id | ForEach-Object { $_.Name })
            $row.Verified = Test-MangaComicFile -Name $names
        } catch {
            Write-DlLog -Level DEBUG -Message "Could not read the file list of nyaa $($row.Id): $($_.Exception.Message)"
        }
    }
    return $rows
}

function Select-MangaNyaaPick {
    <#
    .SYNOPSIS
    The first verified candidate with at least -MinSeeds seeders, or $null.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Candidates = @(),
        [int]$MinSeeds = 1
    )

    foreach ($candidate in $Candidates) {
        if ($candidate.Verified -eq $true -and $candidate.Seeders -ge $MinSeeds) {
            return $candidate
        }
    }
    return $null
}
