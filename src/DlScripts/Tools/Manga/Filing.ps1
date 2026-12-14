# Where manga lands: <root>/<Shelf>/<Series>/<Series> Ch.NNN.cbz, specials under Specials/. Shelf and
# series folders are reused when they exist under a slightly different spelling.

function Format-MangaChapterNumber {
    <#
    .SYNOPSIS
    The integer part to three digits, decimals kept: 1 -> 001, 10.5 -> 010.5, 1200 -> 1200.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Text)

    $parts = $Text -split '\.', 2
    $number = '{0:D3}' -f [int]$parts[0]
    if ($parts.Count -gt 1) {
        $number += '.' + $parts[1]
    }
    return $number
}

function Get-MangaChapterPath {
    <#
    .SYNOPSIS
    The .cbz a chapter is saved as: <Folder>/<Series> Ch.<NNN>.cbz, or <Folder>/Specials/<Series> - <label>.cbz for a special.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Series,
        [Parameter(Mandatory)]$Chapter
    )

    if (-not $Chapter.IsSpecial) {
        return (Join-Path $Folder "$Series Ch.$(Format-MangaChapterNumber -Text $Chapter.NumberText).cbz")
    }
    $label = ([regex]::Replace([regex]::Replace($Chapter.Label, '[<>:"/\\|?*]', ''), '\s+', ' ')).Trim(' ', '.')
    if (-not $label) {
        $label = $Chapter.Id
    }
    return (Join-Path (Join-Path $Folder 'Specials') "$Series - $label.cbz")
}

function Get-MangaSeriesFolder {
    <#
    .SYNOPSIS
    The series folder <Root>/<Shelf>/<Series>, reusing existing spellings of the shelf and the series.
    .DESCRIPTION
    Named after the series title; the query's words when the title has nothing usable in it. Nothing is created.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Shelf,
        [AllowEmptyString()][string]$Title = '',
        [Parameter(Mandatory)][string]$Query
    )

    $shelfFolder = Resolve-DlChildFolder -Parent $Root -Name $Shelf
    if ($Title) {
        try {
            return (Resolve-DlChildFolder -Parent $shelfFolder -Name $Title)
        } catch {
            Write-DlLog -Level DEBUG -Message "'$Title' is not usable as a folder name: $($_.Exception.Message)"
        }
    }
    return (Resolve-DlChildFolder -Parent $shelfFolder -Name $Query)
}
