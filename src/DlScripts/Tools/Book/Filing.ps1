# Where a book lands: <root>/Novels|Textbooks/<Author>/<Title> - <Author> (<Year>).<ext>. Kavita
# ignores files loose in a library root, hence the author folders.

$script:BOOK_UNKNOWN_AUTHOR = 'Unknown Author'
$script:BOOK_TITLE_MAX_LENGTH = 120
$script:BOOK_SHELVES = @{ novel = 'Novels'; textbook = 'Textbooks' }

function Format-BookAuthor {
    <#
    .SYNOPSIS
    Reduces LibGen's author field to one "First Last" name, or 'Unknown Author'.
    .DESCRIPTION
    Takes the first of several authors, drops parenthesised asides and turns "Last, First" around.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Author = '')

    $first = ($Author -split ';')[0]
    $name = ($first -replace '\([^)]*\)', ' ' -replace '\s+', ' ').Trim()
    $parts = @($name -split ',')
    $surname = $parts[0].Trim()
    if ($parts.Count -eq 2 -and $surname -and $surname -notmatch '\s' -and $parts[1].Trim()) {
        $name = $parts[1].Trim() + ' ' + $surname
    } else {
        $name = $parts[0]
    }
    if (-not $name.Trim()) {
        return $script:BOOK_UNKNOWN_AUTHOR
    }
    return $name.Trim()
}

function Format-BookTitle {
    # A safe file name; ALL-CAPS uploads are filed in title case; long titles are cut.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Book)

    try {
        $title = ConvertTo-DlSafeName -Text $Book.Title
    } catch {
        return $Book.Md5
    }
    if ($title -cnotmatch '[a-z]') {
        $title = (Get-Culture).TextInfo.ToTitleCase($title.ToLowerInvariant())
    }
    if ($title.Length -gt $script:BOOK_TITLE_MAX_LENGTH) {
        $title = $title.Substring(0, $script:BOOK_TITLE_MAX_LENGTH).TrimEnd()
    }
    return $title
}

function Get-BookFileName {
    <#
    .SYNOPSIS
    The base name a book is filed under: "Title - Author (Year)", without the extension.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Book)

    $name = "$(Format-BookTitle -Book $Book) - $(Format-BookAuthor -Author $Book.Author)"
    if ($Book.Year -gt 0) {
        $name = "$name ($($Book.Year))"
    }
    return $name
}

function Get-BookAuthorFolder {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)]$Book
    )

    $shelf = Join-Path $Root $script:BOOK_SHELVES[[string]$Book.Kind]
    try {
        return (Resolve-DlChildFolder -Parent $shelf -Name (Format-BookAuthor -Author $Book.Author))
    } catch {
        return (Join-Path $shelf $script:BOOK_UNKNOWN_AUTHOR)
    }
}

function Get-BookTargetPath {
    <#
    .SYNOPSIS
    The full path a book is filed at under -Root, reusing an existing author folder spelled differently.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)]$Book
    )

    $folder = Get-BookAuthorFolder -Root $Root -Book $Book
    return (Join-Path $folder ((Get-BookFileName -Book $Book) + '.' + $Book.Ext))
}
