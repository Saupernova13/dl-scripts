# The index of the multi-file PS2 archive .torrent that backs the rom tool's PS2 fallback: the v1
# infohash, the torrent name, its trackers, and every file's (index, path, length).
#
# File order in a v1 torrent's info dictionary is exactly the file-index order qBittorrent uses
# for per-file priority, so the emitted "index" drives a selective single-file download. The
# bundled torrent lives in data/ beside this file; the index built from it is cached under the data root.

$script:PS2_ARCHIVE_PATH_RX = '(?i)/Sony - PlayStation 2/'
$script:PS2_INDEX_SCHEMA = 1
$script:PS2_DATA_DIR = Join-Path $PSScriptRoot 'data'

function Get-Ps2TrackerList {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Top)

    $seen = New-Object System.Collections.Generic.List[string]
    $urls = New-Object System.Collections.Generic.List[object]
    if ($Top.Contains('announce')) { $urls.Add($Top['announce']) }
    if ($Top.Contains('announce-list') -and $Top['announce-list']) {
        foreach ($tier in $Top['announce-list']) { foreach ($url in $tier) { $urls.Add($url) } }
    }
    foreach ($url in $urls) {
        $text = (ConvertFrom-DlBencodeText $url).Trim()
        if ($text -and -not $seen.Contains($text)) { $seen.Add($text) }
    }
    return , $seen.ToArray()
}

function ConvertTo-Ps2TorrentIndex {
    <#
    .SYNOPSIS
    Builds the index document (schema, source, name, infohash_v1, meta_version, trackers, files) from the bytes of a .torrent.
    .PARAMETER Bytes
    The .torrent file's bytes.
    .PARAMETER SourceName
    The file name recorded in the index source (no path, so no machine detail is committed).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]]$Bytes, [Parameter(Mandatory)][string]$SourceName)

    $infohash = Get-DlTorrentInfoHash -Bytes $Bytes
    $top = ConvertFrom-DlBencode -Bytes $Bytes
    if (-not $top.Contains('info')) { throw 'torrent has no info dict' }
    $info = $top['info']

    $name = if ($info.Contains('name')) { ConvertFrom-DlBencodeText $info['name'] } else { '' }
    $metaVersion = if ($info.Contains('meta version')) { [int]$info['meta version'] } else { $null }
    $files = New-Object System.Collections.Generic.List[object]
    if ($info.Contains('files')) {
        $position = 0
        foreach ($file in $info['files']) {
            $parts = @(if ($file.Contains('path')) { $file['path'] | ForEach-Object { ConvertFrom-DlBencodeText $_ } })
            $relative = if ($name) { (@($name) + $parts) -join '/' } else { $parts -join '/' }
            $length = if ($file.Contains('length')) { [long]$file['length'] } else { 0L }
            $files.Add([ordered]@{ index = $position; path = $relative; length = $length })
            $position++
        }
    } else {
        $length = if ($info.Contains('length')) { [long]$info['length'] } else { 0L }
        $files.Add([ordered]@{ index = 0; path = $name; length = $length })
    }

    return [ordered]@{
        schema       = $script:PS2_INDEX_SCHEMA
        source       = [ordered]@{ name = $SourceName; size = $Bytes.Length }
        name         = $name
        infohash_v1  = $infohash
        meta_version = $metaVersion
        trackers     = (Get-Ps2TrackerList -Top $top)
        files        = $files.ToArray()
    }
}

function Get-Ps2TorrentPath {
    # The bundled archive .torrent, or rom.ps2TorrentPath when the user keeps their own copy.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $configured = [string](Get-DlConfig -Section 'rom').ps2TorrentPath
    if ($configured) {
        return $configured
    }
    return (Join-Path $script:PS2_DATA_DIR 'ps2-redump.torrent')
}

function Get-Ps2IndexPath {
    # The derived index lives in the data root's cache, never in the repository.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return (Join-Path (Join-Path (Get-DlDataRoot) 'cache') 'ps2-index.json')
}

function Update-Ps2TorrentIndex {
    <#
    .SYNOPSIS
    Writes the index JSON for a .torrent unless the existing one records the same infohash; returns 'built' or 'current'.
    .PARAMETER TorrentPath
    The archive .torrent.
    .PARAMETER IndexPath
    Where the index JSON goes (its folder is created).
    .PARAMETER Force
    Rebuild even when the existing index looks current.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$TorrentPath,
        [Parameter(Mandatory)][string]$IndexPath,
        [switch]$Force
    )

    if (-not (Test-Path -LiteralPath $TorrentPath -PathType Leaf)) { throw "torrent not found: $TorrentPath" }
    $bytes = [System.IO.File]::ReadAllBytes($TorrentPath)
    if (-not $Force -and (Test-Path -LiteralPath $IndexPath -PathType Leaf)) {
        try {
            $previous = [System.IO.File]::ReadAllText($IndexPath) | ConvertFrom-Json
            if ([string]$previous.infohash_v1 -eq (Get-DlTorrentInfoHash -Bytes $bytes)) { return 'current' }
        } catch {
            Write-DlLog -Level DEBUG -Message "PS2 index unreadable, rebuilding: $($_.Exception.Message)"
        }
    }
    $document = ConvertTo-Ps2TorrentIndex -Bytes $bytes -SourceName (Split-Path -Leaf $TorrentPath)
    Write-DlTextFile -Path $IndexPath -Content (ConvertTo-Json -InputObject $document -Depth 6 -Compress)
    return 'built'
}

function Import-Ps2Index {
    # The cached index, rebuilt first when it is missing or belongs to another torrent.
    [CmdletBinding()]
    param()

    $indexPath = Get-Ps2IndexPath
    if ((Update-Ps2TorrentIndex -TorrentPath (Get-Ps2TorrentPath) -IndexPath $indexPath) -eq 'built') {
        Write-DlLog -Level INFO -Message 'Built the PS2 archive index.'
    }
    return ([System.IO.File]::ReadAllText($indexPath) | ConvertFrom-Json)
}
