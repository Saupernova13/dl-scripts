# weebcentral.com: its search, series, chapter and image URLs and its HTML. Matching a series to a query,
# ranges, folders and files are the manga tool's; this file fetches pages and parses what comes back.

$script:WEEBCENTRAL_BASE = 'https://weebcentral.com'
$script:WEEBCENTRAL_IMAGE_PATTERN = '(?i)\.(?:png|jpe?g|webp|gif|avif)(?:\?[^/]*)?$'
$script:WEEBCENTRAL_IMAGE_TIMEOUT_SEC = 60

function ConvertTo-WeebCentralText {
    # Tags out, entities decoded, whitespace collapsed.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Html = '')

    $plain = [System.Net.WebUtility]::HtmlDecode([regex]::Replace($Html, '<[^>]*>', ' '))
    return ([regex]::Replace($plain, '\s+', ' ')).Trim()
}

function Get-WeebCentralPage {
    # htmx endpoints answer with a fragment only when HX-Request is set; -Form makes it a POST.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Form
    )

    $arguments = @{ Uri = $Uri; Headers = @{ 'HX-Request' = 'true' } }
    if ($Form) {
        $arguments.Method = 'POST'
        $arguments.Form = $Form
    }
    return (Invoke-DlHttp @arguments)
}

function ConvertFrom-WeebCentralSearchHtml {
    <#
    .SYNOPSIS
    Parses search results into @{ Id; Slug; Title; Url } rows, in the site's order.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Html = '')

    $pattern = '<a\s+href="https://weebcentral\.com/series/([0-9A-Za-z]+)/([^"]*)"[^>]*>(.*?)</a>'
    $rows = foreach ($match in [regex]::Matches($Html, $pattern, 'Singleline')) {
        $title = ConvertTo-WeebCentralText -Html $match.Groups[3].Value
        if ($title) {
            [pscustomobject]@{ Id = $match.Groups[1].Value; Slug = $match.Groups[2].Value; Title = $title; Url = "$script:WEEBCENTRAL_BASE/series/$($match.Groups[1].Value)" }
        }
    }
    return @($rows)
}

function Search-WeebCentral {
    <#
    .SYNOPSIS
    Searches Weeb Central by title and returns the result rows.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Query)

    $html = Get-WeebCentralPage -Uri "$script:WEEBCENTRAL_BASE/search/simple?location=main" -Form @{ text = $Query }
    return @(ConvertFrom-WeebCentralSearchHtml -Html $html)
}

function Get-WeebCentralField {
    # The inner HTML of the <li> that starts with <strong>Label ...</strong>, or '' when absent.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$Label
    )

    $match = [regex]::Match($Html, '<strong>\s*' + [regex]::Escape($Label) + '[^<]*</strong>(.*?)</li>', 'Singleline,IgnoreCase')
    if ($match.Success) {
        return $match.Groups[1].Value
    }
    return ''
}

function Get-WeebCentralFieldItem {
    # The link texts when the field is a list of links, else its plain text split at commas.
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$FieldHtml)

    $items = @([regex]::Matches($FieldHtml, '<a\b[^>]*>(.*?)</a>', 'Singleline') |
            ForEach-Object { ConvertTo-WeebCentralText -Html $_.Groups[1].Value } | Where-Object { $_ })
    if ($items.Count -eq 0) {
        $items = @((ConvertTo-WeebCentralText -Html $FieldHtml) -split '\s*,\s*' | Where-Object { $_ })
    }
    return $items
}

function ConvertFrom-WeebCentralSeriesHtml {
    <#
    .SYNOPSIS
    Parses a series page: Id, Url, Title, Authors, Tags, Type, Status, Year (or $null) and Description.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$Id
    )

    $heading = [regex]::Match($Html, '<h1[^>]*>(.*?)</h1>', 'Singleline')
    $description = [regex]::Match($Html, '<strong>\s*Description\s*</strong>\s*<p[^>]*>(.*?)</p>', 'Singleline,IgnoreCase')
    $year = [regex]::Match((ConvertTo-WeebCentralText -Html (Get-WeebCentralField -Html $Html -Label 'Released')), '\d{4}')
    return [pscustomobject]@{
        Id          = $Id
        Url         = "$script:WEEBCENTRAL_BASE/series/$Id"
        Title       = ConvertTo-WeebCentralText -Html $heading.Groups[1].Value
        Authors     = @(Get-WeebCentralFieldItem -FieldHtml (Get-WeebCentralField -Html $Html -Label 'Author(s)'))
        Tags        = @(Get-WeebCentralFieldItem -FieldHtml (Get-WeebCentralField -Html $Html -Label 'Tags(s)'))
        Type        = ConvertTo-WeebCentralText -Html (Get-WeebCentralField -Html $Html -Label 'Type')
        Status      = ConvertTo-WeebCentralText -Html (Get-WeebCentralField -Html $Html -Label 'Status')
        Year        = $(if ($year.Success) { [int]$year.Value } else { $null })
        Description = ConvertTo-WeebCentralText -Html $description.Groups[1].Value
    }
}

function Get-WeebCentralSeries {
    <#
    .SYNOPSIS
    Reads a series page (see ConvertFrom-WeebCentralSeriesHtml).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    return (ConvertFrom-WeebCentralSeriesHtml -Html (Get-WeebCentralPage -Uri "$script:WEEBCENTRAL_BASE/series/$Id") -Id $Id)
}

function ConvertFrom-WeebCentralChapterHtml {
    <#
    .SYNOPSIS
    Parses the full chapter list into Id, Label, Number, NumberText and IsSpecial, oldest first.
    .DESCRIPTION
    The site lists newest first. Number is a double for a plain "Chapter N" label (also Episode, Ch.,
    Ep.) with NumberText its invariant text; any other label is a special (Number is $null).
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Html = '')

    $pattern = 'href="/chapters/([0-9A-Za-z]+)"(?:(?!href="/chapters/).)*?<span class="">([^<]*)</span>'
    $seen = @{}
    $chapters = @()
    foreach ($match in [regex]::Matches($Html, $pattern, 'Singleline')) {
        $id = $match.Groups[1].Value
        if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        $label = ConvertTo-WeebCentralText -Html $match.Groups[2].Value
        $number = $null
        $text = ''
        $numbered = [regex]::Match($label, '^(?:Chapter|Episode|Ch\.?|Ep\.?)\s*(\d+(?:\.\d+)?)$', 'IgnoreCase')
        if ($numbered.Success) {
            $number = [double]::Parse($numbered.Groups[1].Value, [System.Globalization.CultureInfo]::InvariantCulture)
            $text = $number.ToString([System.Globalization.CultureInfo]::InvariantCulture)
        }
        $chapters += [pscustomobject]@{ Id = $id; Label = $label; Number = $number; NumberText = $text; IsSpecial = ($null -eq $number) }
    }
    [array]::Reverse($chapters)
    return $chapters
}

function Get-WeebCentralChapterList {
    <#
    .SYNOPSIS
    Reads a series' full chapter list, oldest first (see ConvertFrom-WeebCentralChapterHtml).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SeriesId)

    return @(ConvertFrom-WeebCentralChapterHtml -Html (Get-WeebCentralPage -Uri "$script:WEEBCENTRAL_BASE/series/$SeriesId/full-chapter-list"))
}

function ConvertFrom-WeebCentralImageHtml {
    <#
    .SYNOPSIS
    Parses a chapter's page images: absolute https image URLs from <img src>, in page order, without duplicates.
    .DESCRIPTION
    The site's own placeholder (/static/...) is relative, so it never matches.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowEmptyString()][string]$Html = '')

    $urls = @()
    foreach ($match in [regex]::Matches($Html, '<img\b[^>]*?\bsrc="(https://[^"\s]+)"', 'Singleline,IgnoreCase')) {
        $url = [System.Net.WebUtility]::HtmlDecode($match.Groups[1].Value)
        if ($url -match $script:WEEBCENTRAL_IMAGE_PATTERN -and $urls -notcontains $url) {
            $urls += $url
        }
    }
    return $urls
}

function Get-WeebCentralImageUrl {
    <#
    .SYNOPSIS
    Reads the page image URLs of one chapter (see ConvertFrom-WeebCentralImageHtml).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$ChapterId)

    $html = Get-WeebCentralPage -Uri "$script:WEEBCENTRAL_BASE/chapters/$ChapterId/images?is_prev=False&current_page=1&reading_style=long_strip"
    return @(ConvertFrom-WeebCentralImageHtml -Html $html)
}

function Get-WeebCentralImageBytes {
    <#
    .SYNOPSIS
    Downloads one page image into memory; throws when it never arrives or is empty.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Uri)

    $bytes = Invoke-DlHttp -Uri $Uri -As Bytes -TimeoutSec $script:WEEBCENTRAL_IMAGE_TIMEOUT_SEC
    if (-not $bytes -or $bytes.Length -eq 0) {
        throw "The image $Uri came back empty."
    }
    return , $bytes
}
