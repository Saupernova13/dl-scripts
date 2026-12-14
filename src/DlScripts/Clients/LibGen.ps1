# Library Genesis: its search and ads URLs and its HTML. Ranking, paging and filing are the book
# tool's (Tools/Book); this file only fetches one page or one file and parses what comes back.

$script:LIBGEN_PAGE_ATTEMPTS = 2
$script:LIBGEN_MD5_PATTERN = '[0-9a-fA-F]{32}'
$script:LIBGEN_MIN_COLUMNS = 9

function Get-LibGenSearchUrl {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Mirror,
        [Parameter(Mandatory)][string]$Query,
        [int]$Page = 1
    )

    $url = $Mirror.TrimEnd('/') + '/index.php?req=' + [uri]::EscapeDataString($Query) + '&topics%5B%5D=l&topics%5B%5D=f&res=100&filesuns=all'
    if ($Page -gt 1) {
        $url += "&page=$Page"
    }
    return $url
}

function ConvertTo-LibGenText {
    # Markup out, entities decoded, whitespace collapsed.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Html = '')

    $plain = [regex]::Replace($Html, '(?s)<[^>]*>', ' ')
    return ([regex]::Replace([System.Net.WebUtility]::HtmlDecode($plain), '\s+', ' ')).Trim()
}

function ConvertFrom-LibGenRow {
    # One result-table row to a book, or $null for a row that is not a fiction or non-fiction book.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Row)

    $cells = @([regex]::Matches($Row, '(?s)<td[^>]*>(.*?)</td>') | ForEach-Object { $_.Groups[1].Value })
    if ($cells.Count -lt $script:LIBGEN_MIN_COLUMNS) {
        return
    }
    $md5 = [regex]::Match($cells[8], "/ads\.php\?md5=($script:LIBGEN_MD5_PATTERN)")
    $collection = [regex]::Match($cells[0], 'badge-secondary"+>\s*([a-z])\b')
    $title = [regex]::Match($cells[0], '(?s)href="edition\.php\?id=\d+">(.*?)</a>')
    if (-not ($md5.Success -and $collection.Success -and $title.Success) -or $collection.Groups[1].Value -notin 'f', 'l') {
        return
    }
    $year = 0
    [void][int]::TryParse((ConvertTo-LibGenText -Html $cells[3]), [ref]$year)
    return [pscustomobject]@{
        Md5        = $md5.Groups[1].Value.ToLowerInvariant()
        Title      = ConvertTo-LibGenText -Html ([regex]::Replace($title.Groups[1].Value, '(?s)<i>.*?</i>', ''))
        Series     = ConvertTo-LibGenText -Html ([regex]::Match($cells[0], '(?s)^\s*<b>(.*?)</b>').Groups[1].Value)
        Author     = ConvertTo-LibGenText -Html $cells[1]
        Publisher  = ConvertTo-LibGenText -Html $cells[2]
        Year       = $year
        Language   = ConvertTo-LibGenText -Html $cells[4]
        Size       = ConvertTo-LibGenText -Html $cells[6]
        Ext        = (ConvertTo-LibGenText -Html $cells[7]).ToLowerInvariant()
        Collection = $collection.Groups[1].Value
    }
}

function ConvertFrom-LibGenSearchHtml {
    <#
    .SYNOPSIS
    Parses a search results page into rows: Md5, Title, Series, Author, Publisher, Year, Language, Size, Ext, Collection.
    .DESCRIPTION
    Collection is 'f' (fiction) or 'l' (non-fiction); rows from other collections are dropped. A
    page with no results table gives no rows.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Html)

    if ($Html -notmatch 'id="tablelibgen"') {
        return @()
    }
    $books = @(foreach ($row in [regex]::Matches($Html, '(?s)<tr>\s*<td.*?</tr>')) {
        ConvertFrom-LibGenRow -Row $row.Value
    })
    return $books
}

function Search-LibGen {
    <#
    .SYNOPSIS
    Fetches one results page from the first mirror that answers: @{ Mirror; Books }.
    .DESCRIPTION
    A mirror that fails is logged at WARN and the next is tried. Throws when none answers.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Mirrors,
        [Parameter(Mandatory)][string]$Query,
        [int]$Page = 1
    )

    foreach ($mirror in $Mirrors) {
        try {
            $url = Get-LibGenSearchUrl -Mirror $mirror -Query $Query -Page $Page
            $html = Invoke-DlHttp -Uri $url -MaxAttempts $script:LIBGEN_PAGE_ATTEMPTS
            return [pscustomobject]@{ Mirror = $mirror; Books = @(ConvertFrom-LibGenSearchHtml -Html $html) }
        } catch {
            Write-DlLog -Level WARN -Message "Mirror $mirror did not answer: $($_.Exception.Message)"
        }
    }
    throw "No Library Genesis mirror answered (tried: $($Mirrors -join ', '))"
}

function ConvertFrom-LibGenAdsHtml {
    <#
    .SYNOPSIS
    Finds the get.php download link on an ads page and returns it as an absolute URI, or $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$Mirror
    )

    $link = [regex]::Match($Html, "href=`"(get\.php\?md5=$script:LIBGEN_MD5_PATTERN(?:&|&amp;)key=[^`"]+)`"")
    if (-not $link.Success) {
        return $null
    }
    return ($Mirror.TrimEnd('/') + '/' + $link.Groups[1].Value.Replace('&amp;', '&'))
}

function Save-LibGenMirrorFile {
    # One mirror's attempt: ads page, then the file, then the MD5 check (a bad file is deleted).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Md5,
        [Parameter(Mandatory)][string]$Mirror,
        [Parameter(Mandatory)][string]$Path,
        [scriptblock]$OnProgress
    )

    $ads = Invoke-DlHttp -Uri ($Mirror.TrimEnd('/') + "/ads.php?md5=$Md5") -MaxAttempts $script:LIBGEN_PAGE_ATTEMPTS
    $uri = ConvertFrom-LibGenAdsHtml -Html $ads -Mirror $Mirror
    if (-not $uri) {
        throw 'no download link on the ads page'
    }
    $file = Save-DlHttpFile -Uri $uri -Path $Path -OnProgress $OnProgress
    $hash = (Get-FileHash -Algorithm MD5 -LiteralPath $Path).Hash
    if ($hash -ne $Md5.ToUpperInvariant()) {
        Remove-Item -LiteralPath $Path -Force
        throw "MD5 mismatch ($hash)"
    }
    return $file
}

function Save-LibGenFile {
    <#
    .SYNOPSIS
    Downloads a book by MD5 to -Path, trying each mirror until one gives a file with the right hash.
    .DESCRIPTION
    Returns the downloaded-file object of Save-DlHttpFile. Throws, naming every mirror's failure,
    when none worked. -OnProgress is called as { param($done, $total) }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Md5,
        [Parameter(Mandatory)][string[]]$Mirrors,
        [Parameter(Mandatory)][string]$Path,
        [scriptblock]$OnProgress
    )

    $failures = @()
    foreach ($mirror in $Mirrors) {
        try {
            return (Save-LibGenMirrorFile -Md5 $Md5 -Mirror $mirror -Path $Path -OnProgress $OnProgress)
        } catch {
            Write-DlLog -Level WARN -Message "Download via $mirror failed: $($_.Exception.Message)"
            $failures += "$mirror ($($_.Exception.Message))"
        }
    }
    throw "Could not download $Md5 from any mirror: $($failures -join '; ')"
}
