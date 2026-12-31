# getcomics.org: its search and post URLs and its HTML. Ranking, paging, folders and jobs are the
# comics tool's; this file fetches one page or resolves one link and parses what comes back.

$script:GETCOMICS_BASE = 'https://getcomics.org'
$script:GETCOMICS_DLS_PATTERN = 'https://getcomics\.org/dls/[^"]+'
# The mirrors tried in order on a volume-list post: pixeldrain first, then the main server.
$script:GETCOMICS_MIRRORS = @('PIXELDRAIN', 'Link 1')

function ConvertTo-GetComicsText {
    # Markup out, entities decoded, en and em dashes as " - ", whitespace collapsed.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Html = '')

    $plain = [System.Net.WebUtility]::HtmlDecode(([regex]::Replace($Html, '<[^>]*>', ' ')))
    $dashed = [regex]::Replace($plain, '\s*[\u2013\u2014]\s*', ' - ')
    return ([regex]::Replace($dashed, '\s+', ' ')).Trim()
}

function ConvertTo-GetComicsBytes {
    # "242 MB" or "(2.4 GB)" inside a longer text to bytes; 0 when there is no size in it.
    [CmdletBinding()]
    [OutputType([long])]
    param([AllowEmptyString()][string]$Text = '')

    $match = [regex]::Match($Text, '\d+(?:\.\d+)?\s*(?:KB|MB|GB|TB)\b', 'IgnoreCase')
    if (-not $match.Success) {
        return [long]0
    }
    return (ConvertFrom-DlSize -Text $match.Value)
}

function ConvertFrom-GetComicsSearchHtml {
    <#
    .SYNOPSIS
    Parses a search results page into @{ Title; Url } rows, newest first as the site lists them.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Html)

    $rows = foreach ($match in [regex]::Matches($Html, '<h1 class="post-title">\s*<a href="([^"]+)"[^>]*>(.*?)</a>', 'Singleline')) {
        $title = ConvertTo-GetComicsText -Html $match.Groups[2].Value
        if ($title) {
            [pscustomobject]@{ Title = $title; Url = [System.Net.WebUtility]::HtmlDecode($match.Groups[1].Value) }
        }
    }
    return @($rows)
}

function Test-GetComicsNextPage {
    <#
    .SYNOPSIS
    True when a search page links the page after -Page.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [int]$Page = 1
    )

    return [regex]::IsMatch($Html, 'href="[^"]*/page/' + ($Page + 1) + '/')
}

function Search-GetComics {
    <#
    .SYNOPSIS
    Fetches one search page (12 results, newest first): @{ Results; HasNext }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [int]$Page = 1
    )

    $term = [uri]::EscapeDataString($Query).Replace('%20', '+')
    $uri = if ($Page -le 1) { "$script:GETCOMICS_BASE/?s=$term" } else { "$script:GETCOMICS_BASE/page/$Page/?s=$term" }
    $html = Invoke-DlHttp -Uri $uri
    return [pscustomobject]@{ Results = @(ConvertFrom-GetComicsSearchHtml -Html $html); HasNext = (Test-GetComicsNextPage -Html $html -Page $Page) }
}

function New-GetComicsItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$DlsUrl,
        [Parameter(Mandatory)][long]$SizeBytes
    )

    return [pscustomobject]@{ Label = $Label; DlsUrl = [System.Net.WebUtility]::HtmlDecode($DlsUrl); SizeBytes = $SizeBytes }
}

function Get-GetComicsMainItem {
    # The single DOWNLOAD NOW button of a one-file post, or nothing.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Html,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Title,
        [Parameter(Mandatory)][AllowEmptyString()][string]$SizeText
    )

    $button = [regex]::Match($Html, '<a\b[^>]*title="DOWNLOAD NOW"[^>]*>')
    $href = [regex]::Match($button.Value, "href=`"($script:GETCOMICS_DLS_PATTERN)`"")
    if ($button.Success -and $href.Success) {
        return (New-GetComicsItem -Label $Title -DlsUrl $href.Groups[1].Value -SizeBytes (ConvertTo-GetComicsBytes -Text $SizeText))
    }
}

function Get-GetComicsVolumeItem {
    # One volume of a list post: its PIXELDRAIN link, else "Link 1", else nothing.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ListItemHtml)

    foreach ($mirror in $script:GETCOMICS_MIRRORS) {
        $link = [regex]::Match($ListItemHtml, "<a\b[^>]*href=`"($script:GETCOMICS_DLS_PATTERN)`"[^>]*>\s*<span[^>]*>\s*$mirror\s*</span>", 'IgnoreCase')
        if ($link.Success) {
            $text = ConvertTo-GetComicsText -Html $ListItemHtml
            $label = [regex]::Match($text, '^(.*?)\s+:(?:\s|$)').Groups[1].Value
            if (-not $label) {
                $label = $text
            }
            $size = ConvertTo-GetComicsBytes -Text ([regex]::Match($label, '\(([^()]*)\)\s*$').Groups[1].Value)
            return (New-GetComicsItem -Label $label.Trim() -DlsUrl $link.Groups[1].Value -SizeBytes $size)
        }
    }
}

function ConvertFrom-GetComicsPostHtml {
    <#
    .SYNOPSIS
    Parses a post page: @{ Url; Title; Size; Items } where each item is @{ Label; DlsUrl; SizeBytes }.
    .DESCRIPTION
    A post offers one DOWNLOAD NOW file or a list of volumes (PIXELDRAIN link preferred, "Link 1"
    when a volume has none). No items means the post offers only hosts we do not support.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$Url
    )

    $heading = [regex]::Match($Html, '<h1 class="post-title">(.*?)</h1>', 'Singleline')
    $title = ConvertTo-GetComicsText -Html $heading.Groups[1].Value
    $sizeText = [regex]::Match($Html, '<strong>\s*Size\s*:\s*</strong>\s*([^<]+)', 'IgnoreCase').Groups[1].Value.Trim()
    $items = @(Get-GetComicsMainItem -Html $Html -Title $title -SizeText $sizeText)
    if ($items.Count -eq 0) {
        $items = @([regex]::Matches($Html, '<li\b[^>]*>(.*?)</li>', 'Singleline') | ForEach-Object { Get-GetComicsVolumeItem -ListItemHtml $_.Groups[1].Value })
    }
    return [pscustomobject]@{ Url = $Url; Title = $title; Size = $sizeText; Items = $items }
}

function Get-GetComicsPost {
    <#
    .SYNOPSIS
    Reads a getcomics.org post page (see ConvertFrom-GetComicsPostHtml).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Url)

    return (ConvertFrom-GetComicsPostHtml -Html (Invoke-DlHttp -Uri $Url) -Url $Url)
}

function Resolve-GetComicsLink {
    <#
    .SYNOPSIS
    Follows a getcomics.org/dls/ link one hop to the file host's URI; throws when it does not redirect.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$DlsUrl)

    $location = Resolve-DlRedirect -Uri $DlsUrl
    if (-not $location) {
        throw 'the download link did not redirect'
    }
    return $location
}
