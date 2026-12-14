# Which LibGen rows are the book the user asked for, best first (ADR 0012: the same query ranks
# the same way every time, so a number from --list picks the same row under --pick).

$script:BOOK_STOPWORDS = @('a', 'an', 'the', 'and', 'of')
$script:BOOK_MIN_COVERAGE = 0.5

function Get-BookToken {
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowEmptyString()][string]$Text = '')

    $clean = ($Text.ToLowerInvariant() -replace '[^\p{L}\p{N}]+', ' ').Trim()
    if (-not $clean) {
        return @()
    }
    return @($clean -split ' ' | Where-Object { $script:BOOK_STOPWORDS -notcontains $_ })
}

function Get-BookMatchScore {
    # Coverage: the share of query words found in title, series or author. Extra: title words the query lacks.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)]$Book
    )

    $wanted = @(Get-BookToken -Text $Query)
    $title = @(Get-BookToken -Text $Book.Title)
    $all = $title + @(Get-BookToken -Text $Book.Series) + @(Get-BookToken -Text $Book.Author)
    $coverage = 0.0
    if ($wanted.Count -gt 0) {
        $coverage = @($wanted | Where-Object { $all -contains $_ }).Count / $wanted.Count
    }
    return [pscustomobject]@{
        Coverage = $coverage
        Extra    = @($title | Where-Object { $wanted -notcontains $_ }).Count
    }
}

function Test-BookLanguage {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]$Book,
        [string]$Language
    )

    return [bool]($Book.Language -and $Book.Language.ToLowerInvariant().Contains($Language.ToLowerInvariant()))
}

function Test-LibGenExactHit {
    <#
    .SYNOPSIS
    True when a row in -Language matches every query word and its title has no extra words.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Books,
        [Parameter(Mandatory)][string]$Query,
        [string]$Language
    )

    foreach ($book in $Books) {
        if ($Language -and -not (Test-BookLanguage -Book $book -Language $Language)) {
            continue
        }
        $score = Get-BookMatchScore -Query $Query -Book $book
        if ($score.Coverage -eq 1 -and $score.Extra -eq 0) {
            return $true
        }
    }
    return $false
}

function Get-BookScoredRow {
    # Rows in -Language (all rows when none is), each with its score, best match first.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Books,
        [Parameter(Mandatory)][string]$Query,
        [string]$Language
    )

    if ($Language) {
        $inLanguage = @($Books | Where-Object { Test-BookLanguage -Book $_ -Language $Language })
        if ($inLanguage.Count -gt 0) {
            $Books = $inLanguage
        }
    }
    $scored = @($Books | ForEach-Object {
            $score = Get-BookMatchScore -Query $Query -Book $_
            [pscustomobject]@{ Book = $_; Coverage = $score.Coverage; Extra = $score.Extra }
        })
    return @($scored | Sort-Object -Property @{ Expression = 'Coverage'; Descending = $true }, @{ Expression = 'Extra'; Descending = $false })
}

function Get-BookShelf {
    # The shelf is a vote of every row that matches as well as the best one: LibGen files some
    # novels under non-fiction ("Dune" pdf), and one row should not move a novel.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object[]]$Sorted)

    $top = @($Sorted | Where-Object { $_.Coverage -eq $Sorted[0].Coverage })
    $fiction = @($top | Where-Object { $_.Book.Collection -eq 'f' }).Count
    if ($fiction -ge ($top.Count - $fiction)) {
        return 'f'
    }
    return 'l'
}

function Select-LibGenBook {
    <#
    .SYNOPSIS
    Ranks rows for a query: the matching shelf's formats only, best match first, then format preference, then newest, then by md5 so the order never depends on the sort's stability.
    .DESCRIPTION
    Returns the rows with a Kind ('novel' or 'textbook') added. A query whose best row covers
    less than half its words matches nothing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Books,
        [Parameter(Mandatory)][string]$Query,
        [string]$Language,
        [Parameter(Mandatory)][string[]]$NovelFormats,
        [Parameter(Mandatory)][string[]]$TextbookFormats
    )

    $sorted = @(Get-BookScoredRow -Books $Books -Query $Query -Language $Language)
    if ($sorted.Count -eq 0 -or $sorted[0].Coverage -lt $script:BOOK_MIN_COVERAGE) {
        return @()
    }
    $novel = (Get-BookShelf -Sorted $sorted) -eq 'f'
    $kind = if ($novel) { 'novel' } else { 'textbook' }
    $formats = if ($novel) { $NovelFormats } else { $TextbookFormats }
    $keep = @($sorted | Where-Object { $formats -contains $_.Book.Ext })
    $ranked = @($keep | Sort-Object -Property `
        @{ Expression = 'Coverage'; Descending = $true }, `
        @{ Expression = 'Extra'; Descending = $false }, `
        @{ Expression = { [array]::IndexOf($formats, $_.Book.Ext) }; Descending = $false }, `
        @{ Expression = { $_.Book.Year }; Descending = $true }, ` 
        @{ Expression = { $_.Book.Md5 }; Descending = $false })
    return @($ranked | ForEach-Object { $_.Book | Select-Object -Property *, @{ Name = 'Kind'; Expression = { $kind } } })
}
