# nyaa.si: its search URL and its HTML. What a row is worth (relevance, ranking, which category a tool
# wants) is the calling tool's; this file fetches a page and parses what comes back.

$script:NYAA_BASE = 'https://nyaa.si'
$script:NYAA_ROW_PATTERN = '<tr\s+class="(?:success|default|danger)"[^>]*>(.*?)</tr>'
$script:NYAA_FILE_PATTERN = '<li><i class="fa fa-file"></i>(.*?)\s*<span class="file-size">\(?([^)<]*)\)?</span>'

function ConvertTo-NyaaSize {
    # "240.7 MiB" to bytes; 0 when the text is not a size.
    [CmdletBinding()]
    [OutputType([long])]
    param([AllowEmptyString()][string]$Text = '')

    try {
        return (ConvertFrom-DlSize -Text $Text)
    } catch {
        return [long]0
    }
}

function ConvertTo-NyaaCount {
    [CmdletBinding()]
    [OutputType([int])]
    param([AllowEmptyString()][string]$Text = '')

    if ($Text -match '^\d+$') {
        return [int]$Text
    }
    return 0
}

function ConvertFrom-NyaaSearchHtml {
    <#
    .SYNOPSIS
    Parses a search page into rows: Id, Title, Url, TorrentUrl, Magnet, Size, SizeBytes, Seeders, Leechers, Date.
    .DESCRIPTION
    The cells with class text-center hold, in order: the download links (no text), size, date,
    seeders, leechers and downloads. A row missing any of its parts is left out.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Html = '')

    $rows = foreach ($row in [regex]::Matches($Html, $script:NYAA_ROW_PATTERN, 'Singleline')) {
        $cells = $row.Groups[1].Value
        $id = [regex]::Match($cells, 'href="/view/(\d+)"')
        $title = [regex]::Match($cells, 'href="/view/\d+" title="([^"]*)"')
        $magnet = [regex]::Match($cells, 'href="(magnet:\?[^"]+)"')
        $values = @([regex]::Matches($cells, '<td class="text-center"[^>]*>\s*([^<]+?)\s*</td>') | ForEach-Object { $_.Groups[1].Value })
        if (-not $id.Success -or -not $title.Success -or -not $magnet.Success -or $values.Count -lt 5) {
            continue
        }
        [pscustomobject]@{
            Id         = $id.Groups[1].Value
            Title      = [System.Net.WebUtility]::HtmlDecode($title.Groups[1].Value)
            Url        = "$script:NYAA_BASE/view/$($id.Groups[1].Value)"
            TorrentUrl = "$script:NYAA_BASE/download/$($id.Groups[1].Value).torrent"
            Magnet     = [System.Net.WebUtility]::HtmlDecode($magnet.Groups[1].Value)
            Size       = $values[0]
            SizeBytes  = ConvertTo-NyaaSize -Text $values[0]
            Date       = $values[1]
            Seeders    = ConvertTo-NyaaCount -Text $values[2]
            Leechers   = ConvertTo-NyaaCount -Text $values[3]
        }
    }
    return @($rows)
}

function Search-Nyaa {
    <#
    .SYNOPSIS
    Fetches one search page of a category, best first by -Sort, and returns its rows.
    .PARAMETER Query
    The search text.
    .PARAMETER Category
    nyaa's category code, such as 3_1 (Literature - English-translated).
    .PARAMETER Sort
    The column to sort by, descending.
    .PARAMETER Page
    The result page, from 1.
    .PARAMETER Filter
    nyaa's trust filter: 0 everything, 1 no remakes, 2 trusted uploaders only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][ValidatePattern('^\d+_\d+$')][string]$Category,
        [ValidateSet('seeders', 'leechers', 'downloads', 'size', 'id', 'comments')][string]$Sort = 'seeders',
        [int]$Page = 1,
        [ValidateRange(0, 2)][int]$Filter = 0
    )

    $uri = "$script:NYAA_BASE/?f=$Filter&c=$Category&q=$([uri]::EscapeDataString($Query))&s=$Sort&o=desc"
    if ($Page -gt 1) {
        $uri += "&p=$Page"
    }
    return @(ConvertFrom-NyaaSearchHtml -Html (Invoke-DlHttp -Uri $uri))
}

function ConvertFrom-NyaaFileListHtml {
    <#
    .SYNOPSIS
    Parses a view page's file list into @{ Name; Size } entries.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Html = '')

    $files = foreach ($match in [regex]::Matches($Html, $script:NYAA_FILE_PATTERN, 'Singleline')) {
        [pscustomobject]@{
            Name = [System.Net.WebUtility]::HtmlDecode($match.Groups[1].Value).Trim()
            Size = $match.Groups[2].Value.Trim()
        }
    }
    return @($files)
}

function Get-NyaaFileList {
    <#
    .SYNOPSIS
    Reads the file list of the torrent with this nyaa id.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    return @(ConvertFrom-NyaaFileListHtml -Html (Invoke-DlHttp -Uri "$script:NYAA_BASE/view/$Id"))
}
