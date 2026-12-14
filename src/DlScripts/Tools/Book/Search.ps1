# Reading LibGen result pages for the book tool. Paging policy lives here; the client fetches one
# page. LibGen pages hold 25 rows and rank popular titles poorly: "Dune" itself first shows up on
# page 3 of "Dune Herbert", so page 1 is followed by more pages from the mirror that answered.

function Add-BookRow {
    # Appends the rows of a page whose md5 has not been seen; returns the new total.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.ArrayList]$Rows,
        [Parameter(Mandatory)][hashtable]$Seen,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Page
    )

    foreach ($row in $Page) {
        if (-not $Seen.ContainsKey($row.Md5)) {
            $Seen[$row.Md5] = $true
            [void]$Rows.Add($row)
        }
    }
}

function Read-BookPage {
    # A later page, or $null when it cannot be read (the rows already found are still good).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Mirror,
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][int]$Page
    )

    try {
        return (Search-LibGen -Mirrors @($Mirror) -Query $Query -Page $Page).Books
    } catch {
        Write-DlLog -Level DEBUG -Message "Page $Page from $Mirror failed: $($_.Exception.Message)"
    }
}

function Find-BookRow {
    <#
    .SYNOPSIS
    Searches LibGen: page 1, then more pages until an exact hit, an empty page or -Pages.
    .DESCRIPTION
    Returns @{ Mirror; Books } with repeated rows dropped. Throws when no mirror answers page 1.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Mirrors,
        [Parameter(Mandatory)][string]$Query,
        [string]$Language,
        [Parameter(Mandatory)][int]$Pages
    )

    $first = Search-LibGen -Mirrors $Mirrors -Query $Query -Page 1
    $rows = New-Object System.Collections.ArrayList
    $seen = @{}
    Add-BookRow -Rows $rows -Seen $seen -Page @($first.Books)
    for ($page = 2; $page -le $Pages -and $rows.Count -gt 0 -and -not (Test-LibGenExactHit -Books @($rows) -Query $Query -Language $Language); $page++) {
        $more = @(Read-BookPage -Mirror $first.Mirror -Query $Query -Page $page)
        if ($more.Count -eq 0) {
            break
        }
        Add-BookRow -Rows $rows -Seen $seen -Page $more
    }
    return [pscustomobject]@{ Mirror = $first.Mirror; Books = @($rows) }
}
