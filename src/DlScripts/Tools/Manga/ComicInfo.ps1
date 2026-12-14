# ComicInfo.xml, the metadata Kavita and other readers pick up from inside a .cbz.

function Format-MangaXmlElement {
    # One indented element, or nothing when the value is empty. Control characters are dropped, markup escaped.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        $Value
    )

    if (-not $Value) {
        return
    }
    $clean = [regex]::Replace([string]$Value, '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')
    return "  <$Name>$([System.Security.SecurityElement]::Escape($clean))</$Name>"
}

function New-MangaComicInfo {
    <#
    .SYNOPSIS
    Builds the ComicInfo 2.0 XML of one chapter, elements in the schema's order.
    .DESCRIPTION
    Manga is YesAndRightToLeft only on the Manga shelf: manhwa and webtoons read top to bottom. A
    special has no Number.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Series,
        [Parameter(Mandatory)]$Chapter,
        [Parameter(Mandatory)][string]$Shelf,
        [Parameter(Mandatory)][int]$PageCount
    )

    $lines = @(
        '<?xml version="1.0" encoding="utf-8"?>'
        '<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">'
        (Format-MangaXmlElement -Name 'Title' -Value $Chapter.Label)
        (Format-MangaXmlElement -Name 'Series' -Value $Series.Title)
        $(if (-not $Chapter.IsSpecial) { Format-MangaXmlElement -Name 'Number' -Value $Chapter.NumberText })
        (Format-MangaXmlElement -Name 'Summary' -Value $Series.Description)
        (Format-MangaXmlElement -Name 'Year' -Value $Series.Year)
        (Format-MangaXmlElement -Name 'Writer' -Value (@($Series.Authors) -join ', '))
        (Format-MangaXmlElement -Name 'Genre' -Value (@($Series.Tags) -join ', '))
        (Format-MangaXmlElement -Name 'Web' -Value $Series.Url)
        "  <PageCount>$PageCount</PageCount>"
        '  <LanguageISO>en</LanguageISO>'
        "  <Manga>$(if ($Shelf -eq 'Manga') { 'YesAndRightToLeft' } else { 'No' })</Manga>"
        '</ComicInfo>'
    )
    return (($lines | Where-Object { $_ }) -join "`n") + "`n"
}
