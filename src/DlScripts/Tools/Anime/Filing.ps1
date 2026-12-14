# Where anime goes: a series torrent into <anime series root>\<Show> (an existing folder of that show
# is reused, no season folder), a movie loose in the anime movie root.

function Get-AnimeShowName {
    # The show in a release name: the leading "[Group]" tags dropped, then everything up to " - 05", a bracket, a resolution, "Batch" or "Complete".
    [CmdletBinding()]
    param([AllowEmptyString()][string]$TorrentName = '')

    if (-not $TorrentName) {
        return $null
    }
    $text = $TorrentName -replace '[._]', ' '
    $text = $text -replace '^\s*(\[[^\]]*\]\s*)+', ''
    $match = [regex]::Match($text, '\s+-\s+\d+|\[|\(|\b\d{3,4}p\b|\bBatch\b|\bComplete\b', 'IgnoreCase')
    if ($match.Success) {
        $text = $text.Substring(0, $match.Index)
    }
    return (ConvertTo-TvFolderName -Text $text)
}

function Get-AnimeSavePath {
    <#
    .SYNOPSIS
    Returns the folder a torrent is saved into: for a series <Root>\<Show> (the show from the release name, else -Fallback, else -Root itself), for a movie -Root.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [AllowEmptyString()][string]$TorrentName = '',
        [string]$Fallback,
        [Parameter(Mandatory)][ValidateSet('series', 'movie')][string]$Kind
    )

    if ($Kind -eq 'movie') {
        return $Root
    }
    $show = Get-AnimeShowName -TorrentName $TorrentName
    if (-not $show) {
        $show = ConvertTo-TvFolderName -Text $Fallback
    }
    if (-not $show) {
        return $Root
    }
    return (Resolve-TvShowFolder -Root $Root -Name $show)
}
