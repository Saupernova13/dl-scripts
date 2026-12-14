# dl book: a book or textbook from Library Genesis, filed into the library (ADR 0012: --list, --pick).

$script:BOOK_TRY_COUNT = 3

Register-DlConfigDefaults -Section 'book' -Values @{
    mirrors         = @('https://libgen.la', 'https://libgen.li', 'https://libgen.gl', 'https://libgen.bz', 'https://libgen.vg')
    language        = 'English'
    novelFormats    = @('epub', 'azw3', 'mobi', 'pdf')
    textbookFormats = @('pdf', 'epub', 'djvu')
    maxResults      = 10
    searchPages     = 4
}

function Format-BookLabel {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)]$Book
    )

    $year = if ($Book.Year -gt 0) { " ($($Book.Year))" } else { '' }
    return "[$Index] $($Book.Title) - $(Format-BookAuthor -Author $Book.Author)$year $($Book.Ext) $($Book.Size) [$($Book.Kind)]"
}

function ConvertTo-BookItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)]$Book,
        [Parameter(Mandatory)][string]$Root
    )

    return [pscustomobject]@{
        index  = $Index
        title  = $Book.Title
        author = Format-BookAuthor -Author $Book.Author
        year   = $Book.Year
        format = $Book.Ext
        size   = $Book.Size
        kind   = $Book.Kind
        path   = Get-BookTargetPath -Root $Root -Book $Book
        label  = Format-BookLabel -Index $Index -Book $Book
    }
}

function New-BookListResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][object[]]$Shown,
        [Parameter(Mandatory)][string]$Root
    )

    $items = @(for ($i = 0; $i -lt $Shown.Count; $i++) { ConvertTo-BookItem -Index ($i + 1) -Book $Shown[$i] -Root $Root })
    $message = "$($items.Count) candidate(s). Download one with: dl book ""$Query"" --pick <n>"
    return (New-DlResult -Tool 'book' -Status listed -Title $Query -Message $message -Data @{ items = $items; destination = $Root })
}

function New-BookNotFoundResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows
    )

    $message = "No match for $Query."
    if ($Rows.Count -gt 0) {
        $formats = @($Rows | ForEach-Object { $_.Ext } | Sort-Object -Unique) -join ', '
        $message += " Rows were found but none in an allowed format. Formats seen: $formats"
    }
    return (New-DlResult -Tool 'book' -Status notFound -Title $Query -Message $message)
}

function Save-BookCandidate {
    # Downloads one candidate to its target path and returns the saved result.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Book,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string[]]$Mirrors,
        [Parameter(Mandatory)][string]$Root
    )

    $label = "Downloading $($Book.Title)"
    Write-DlLog -Level INFO -Message "Downloading: $($Book.Title) ($($Book.Ext), $($Book.Size))"
    try {
        Save-LibGenFile -Md5 $Book.Md5 -Mirrors $Mirrors -Path $Target -OnProgress {
            param($done, $total)
            Write-DlProgress -Text $label -Fraction $(if ($total -gt 0) { $done / $total } else { -1 })
        } | Out-Null
    } finally {
        Clear-DlProgress
    }
    $data = @{ paths = @($Target); author = (Format-BookAuthor -Author $Book.Author); format = $Book.Ext; kind = $Book.Kind; destination = $Root }
    return (New-DlResult -Tool 'book' -Status saved -Title $Book.Title -Message "Saved: $Target" -Data $data)
}

function Save-FirstBookCandidate {
    # Tries each candidate in order: an existing file ends it as upToDate, a download as saved.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Candidates,
        [Parameter(Mandatory)][string[]]$Mirrors,
        [Parameter(Mandatory)][string]$Root
    )

    $failures = @()
    foreach ($book in $Candidates) {
        $target = Get-BookTargetPath -Root $Root -Book $book
        $existing = Find-DlExistingFile -Folder (Split-Path -Parent $target) -Name ([System.IO.Path]::GetFileNameWithoutExtension($target)) -Extension $book.Ext
        if ($existing) {
            return (New-DlResult -Tool 'book' -Status upToDate -Title $book.Title -Message "Already in the library: $($existing.FullName)" -Data @{ paths = @($existing.FullName) })
        }
        try {
            return (Save-BookCandidate -Book $book -Target $target -Mirrors $Mirrors -Root $Root)
        } catch {
            Write-DlLog -Level WARN -Message "Could not download $($book.Title): $($_.Exception.Message)"
            $failures += "$($book.Title): $($_.Exception.Message)"
        }
    }
    throw "Download failed for every candidate tried. $($failures -join ' | ')"
}

function Select-BookToTry {
    # --pick n downloads only candidate n of those shown; otherwise the top few of the whole ranking.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Candidates,
        [Parameter(Mandatory)][object[]]$Shown,
        [Nullable[int]]$Pick
    )

    if ($null -eq $Pick) {
        return @($Candidates | Select-Object -First $script:BOOK_TRY_COUNT)
    }
    if ($Pick -lt 1 -or $Pick -gt $Shown.Count) {
        throw (New-DlUsageError -Message "--pick must be between 1 and $($Shown.Count) (list the candidates with: dl book ""<query>"" --list).")
    }
    return @($Shown[$Pick - 1])
}

function Invoke-DlBook {
    <#
    .SYNOPSIS
    Books, novels and textbooks from Library Genesis, filed under Novels or Textbooks by author.
    .DESCRIPTION
    Searches, ranks the rows and downloads the best, trying the next two when one fails. --list
    shows the numbered candidates and downloads nothing; --pick <n> downloads candidate n.
    .PARAMETER Query
    The title, and the author if you know it, e.g. Gods and Generals Shaara.
    .PARAMETER Dest
    The library root to file under; the default is the drive registry's choice for books.
    .PARAMETER List
    Show the numbered candidates and where each would be filed, and download nothing.
    .PARAMETER Pick
    Download only this candidate from the --list numbering.
    .PARAMETER MaxResults
    How many candidates to list or allow --pick to choose from; the default is the book.maxResults config.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query,
        [string]$Dest,
        [switch]$List,
        [int]$Pick,
        [int]$MaxResults
    )

    $config = Get-DlConfig -Section 'book'
    if (-not $MaxResults) {
        $MaxResults = [int]$config.maxResults
    }
    $root = Resolve-DlDestination -Media book -Override $Dest
    Write-DlLog -Level INFO -Message "Searching Library Genesis for: $Query"
    $search = Find-BookRow -Mirrors @($config.mirrors) -Query $Query -Language $config.language -Pages ([int]$config.searchPages)
    $candidates = @(Select-LibGenBook -Books $search.Books -Query $Query -Language $config.language -NovelFormats @($config.novelFormats) -TextbookFormats @($config.textbookFormats))
    if ($candidates.Count -eq 0) {
        return (New-BookNotFoundResult -Query $Query -Rows $search.Books)
    }
    $shown = @($candidates | Select-Object -First $MaxResults)
    if ($List) {
        return (New-BookListResult -Query $Query -Shown $shown -Root $root)
    }
    $mirrors = @($search.Mirror) + @($config.mirrors | Where-Object { $_ -ne $search.Mirror })
    $chosen = if ($PSBoundParameters.ContainsKey('Pick')) { $Pick } else { $null }
    $toTry = Select-BookToTry -Candidates $candidates -Shown $shown -Pick $chosen
    return (Save-FirstBookCandidate -Candidates $toTry -Mirrors $mirrors -Root $root)
}

Register-DlCommand -Name 'book' -Function 'Invoke-DlBook' -Summary 'Books, novels and textbooks from Library Genesis'
