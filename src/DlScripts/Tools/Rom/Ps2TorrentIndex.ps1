# The index of the multi-file PS2 archive .torrent that backs the rom tool's PS2 fallback: the v1
# infohash, the torrent name, its trackers, and every file's (index, path, length).
#
# File order in a v1 torrent's info dictionary is exactly the file-index order qBittorrent uses
# for per-file priority, so the emitted "index" drives a selective single-file download. The
# bundled torrent and its prebuilt index live in data/ beside this file.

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

function Update-Ps2TorrentIndex {
    <#
    .SYNOPSIS
    Writes the index JSON for a .torrent unless an index recording the same torrent size already exists; returns 'built' or 'current'.
    .PARAMETER TorrentPath
    The archive .torrent.
    .PARAMETER IndexPath
    Where the index JSON goes.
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
    $size = (Get-Item -LiteralPath $TorrentPath).Length
    # Byte size only: stable across machines, and it keeps no absolute path in the committed
    # index. A 20+ MB archive torrent will not collide on size in practice.
    if (-not $Force -and (Test-Path -LiteralPath $IndexPath -PathType Leaf)) {
        try {
            $previous = [System.IO.File]::ReadAllText($IndexPath) | ConvertFrom-Json
            if ([long]$previous.source.size -eq $size) { return 'current' }
        } catch {
            Write-DlLog -Level DEBUG -Message "PS2 index unreadable, rebuilding: $($_.Exception.Message)"
        }
    }
    $document = ConvertTo-Ps2TorrentIndex -Bytes ([System.IO.File]::ReadAllBytes($TorrentPath)) -SourceName (Split-Path -Leaf $TorrentPath)
    Write-DlTextFile -Path $IndexPath -Content (ConvertTo-Json -InputObject $document -Depth 6 -Compress)
    return 'built'
}
