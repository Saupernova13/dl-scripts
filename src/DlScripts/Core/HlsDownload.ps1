# Fetching and saving HLS streams on the HTTP engine (ADR 0006): the playlist, a size estimate,
# whole-file and segment downloads, and the ffmpeg remux. Parsing is in Hls.ps1.

function Invoke-DlHlsRequest {
    # Runs -Script with an HTTP session built from -Headers, unless one is given, and disposes what it built.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$Script,
        [hashtable]$Headers = @{},
        $Session
    )

    $owned = -not $Session
    if ($owned) {
        $Session = New-DlHttpSession -Headers $Headers
    }
    try {
        return (& $Script $Session)
    } finally {
        if ($owned) {
            $Session.Client.Dispose()
        }
    }
}

function Get-DlHlsMedia {
    <#
    .SYNOPSIS
    Fetches the media playlist behind an HLS URL (a master resolves to its best variant) and returns @{ Uri; Playlist }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)]$Session
    )

    $text = Invoke-DlHttp -Uri $Uri -Session $Session
    $variant = Get-DlHlsBestVariant -Text $text -BaseUri $Uri
    if ($variant) {
        Write-DlLog -Level DEBUG -Message 'HLS master playlist: using the highest bandwidth variant'
        $Uri = $variant
        $text = Invoke-DlHttp -Uri $Uri -Session $Session
    }
    return [pscustomobject]@{ Uri = $Uri; Playlist = (Read-DlHlsMediaPlaylist -Text $text -BaseUri $Uri) }
}

function Get-DlStreamSize {
    <#
    .SYNOPSIS
    Returns the size in bytes of what a stream URL leads to without downloading video, or $null when unknown.
    .DESCRIPTION
    A direct file is measured with a HEAD; an HLS playlist that is byte ranges of whole files by the
    sum of those files. Segmented HLS and any failure give $null: a size is only an estimate.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Headers = @{},
        $Session
    )

    try {
        return (Invoke-DlHlsRequest -Headers $Headers -Session $Session -Script {
                param($Active)
                if ($Uri -notmatch '\.m3u8(\?|#|$)') {
                    return (Get-DlRemoteLength -Uri $Uri -Session $Active)
                }
                $files = Get-DlHlsWholeFile -Playlist (Get-DlHlsMedia -Uri $Uri -Session $Active).Playlist
                if (-not $files) {
                    return $null
                }
                return [long](@($files | ForEach-Object { [long]$_.Length } | Measure-Object -Sum).Sum)
            })
    } catch {
        Write-DlLog -Level DEBUG -Message "Size of $Uri is unknown: $($_.Exception.Message)"
        return $null
    }
}

function Send-DlCappedProgress {
    # Reports progress, and throws when the output has grown past the cap (MaxBytes 0 means none).
    [CmdletBinding()]
    param(
        [scriptblock]$OnProgress,
        [Parameter(Mandatory)][long]$Done,
        [Parameter(Mandatory)][long]$Total,
        [long]$MaxBytes = 0
    )

    if ($MaxBytes -gt 0 -and $Done -gt $MaxBytes) {
        $failure = New-Object System.InvalidOperationException -ArgumentList "Download passed the cap of $(Format-DlBytes -Bytes $MaxBytes); aborted."
        $failure.Data['DlCap'] = $true
        throw $failure
    }
    if ($OnProgress) {
        & $OnProgress $Done $Total
    }
}

function Save-DlHlsFile {
    # Byte ranges of whole files: each file is downloaded once with Save-DlHttpFile (so it resumes),
    # then the files are joined in playlist order. One file goes straight to -Path.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$File,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Session,
        [scriptblock]$OnProgress,
        [long]$MaxBytes = 0
    )

    # Plain scriptblock, not a closure, with names no callee reuses: dynamic scope would otherwise hand it
    # Save-DlHttpFile's own $OnProgress and $Total.
    $hlsReport = $OnProgress
    $hlsCap = $MaxBytes
    $hlsTotal = [long](@($File | ForEach-Object { [long]$_.Length } | Measure-Object -Sum).Sum)
    $hlsBase = [long]0
    $progress = { param($written, $size) Send-DlCappedProgress -OnProgress $hlsReport -Done ($hlsBase + $written) -Total $hlsTotal -MaxBytes $hlsCap }
    if ($File.Count -eq 1) {
        [void](Save-DlHttpFile -Uri $File[0].Uri -Path $Path -Session $Session -OnProgress $progress)
        return
    }
    $pieces = @()
    foreach ($entry in $File) {
        $piece = "$Path.piece$($pieces.Count)"
        $pieces += $piece
        $saved = Save-DlHttpFile -Uri $entry.Uri -Path $piece -Session $Session -OnProgress $progress
        $hlsBase += $saved.Bytes
    }
    $out = [System.IO.File]::Create("$Path.part")
    try {
        foreach ($piece in $pieces) {
            $in = [System.IO.File]::OpenRead($piece)
            try { $in.CopyTo($out) } finally { $in.Dispose() }
        }
    } finally {
        $out.Dispose()
    }
    Move-Item -LiteralPath "$Path.part" -Destination $Path -Force
    foreach ($piece in $pieces) {
        Remove-Item -LiteralPath $piece -Force
    }
}

function Get-DlHlsBytes {
    # shortcut: a segment is held whole in memory (a few MB), upgrade if a source ships huge segments.
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)]$Session,
        $Range
    )

    $headers = @{}
    $value = Get-DlHlsRangeHeader -Range $Range
    if ($value) {
        $headers['Range'] = $value
    }
    $bytes = Invoke-DlHttp -Uri $Uri -Session $Session -Headers $headers -As Bytes
    return , $bytes
}

function Save-DlHlsSegment {
    # Segment by segment (decrypting AES-128) into <Path>.part, then the rename. A failure removes the .part.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Playlist,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Session,
        [scriptblock]$OnProgress,
        [long]$MaxBytes = 0
    )

    $part = "$Path.part"
    $keys = @{}
    $stream = [System.IO.File]::Create($part)
    try {
        if ($Playlist.Map) {
            $init = Get-DlHlsBytes -Uri $Playlist.Map -Session $Session
            $stream.Write($init, 0, $init.Length)
        }
        foreach ($segment in $Playlist.Segments) {
            $data = $null
            if ($segment.Key) {
                if (-not $keys.ContainsKey($segment.Key.Uri)) {
                    $keys[$segment.Key.Uri] = Get-DlHlsBytes -Uri $segment.Key.Uri -Session $Session
                }
                $encrypted = Get-DlHlsBytes -Uri $segment.Uri -Session $Session -Range $segment.Range
                $iv = Get-DlHlsIvBytes -IvText $segment.Key.IvText -Sequence $segment.Sequence
                $data = ConvertFrom-DlHlsSegment -Data $encrypted -Key $keys[$segment.Key.Uri] -Vector $iv
            } else {
                $data = Get-DlHlsBytes -Uri $segment.Uri -Session $Session -Range $segment.Range
            }
            $stream.Write($data, 0, $data.Length)
            Send-DlCappedProgress -OnProgress $OnProgress -Done $stream.Length -Total 0 -MaxBytes $MaxBytes
        }
    } catch {
        $stream.Dispose()
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        throw
    }
    $stream.Dispose()
    Move-Item -LiteralPath $part -Destination $Path -Force
}

function Save-DlHlsStream {
    <#
    .SYNOPSIS
    Downloads an HLS stream to -Path (a .ts) through a .part file and returns @{ Path; Bytes }.
    .DESCRIPTION
    A playlist that is byte ranges of whole files downloads each file once with Save-DlHttpFile, so a
    rerun continues the partial file and skips finished ones. Anything else goes segment by
    segment, AES-128 segments decrypted; that restarts from zero on a rerun. Throws, leaving no
    partial output behind for the segment path, when the output passes -MaxBytes.
    .PARAMETER Uri
    The master or media playlist URL.
    .PARAMETER Path
    The final .ts file.
    .PARAMETER Headers
    Request headers for every request (a Referer, for instance), used when no -Session is given.
    .PARAMETER Session
    An HTTP session; tests pass one on a fake handler.
    .PARAMETER OnProgress
    Called as { param($done, $total) } with the bytes written so far; the total is 0 for segmented streams.
    .PARAMETER MaxBytes
    Abort once the output passes this many bytes; 0 means no limit.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$Path,
        [hashtable]$Headers = @{},
        $Session,
        [scriptblock]$OnProgress,
        [long]$MaxBytes = 0
    )

    Initialize-DlDirectory -Path (Split-Path -Parent $Path) | Out-Null
    $arguments = @{ Path = $Path; OnProgress = $OnProgress; MaxBytes = $MaxBytes; Uri = $Uri }
    Invoke-DlHlsRequest -Headers $Headers -Session $Session -Script {
        param($Active)
        $media = Get-DlHlsMedia -Uri $arguments.Uri -Session $Active
        if (@($media.Playlist.Segments).Count -eq 0) {
            throw 'HLS playlist has no segments.'
        }
        $files = Get-DlHlsWholeFile -Playlist $media.Playlist
        try {
            if ($files) {
                Write-DlLog -Level DEBUG -Message "HLS playlist is byte ranges of $(@($files).Count) file(s); downloading each once"
                Save-DlHlsFile -File @($files) -Path $arguments.Path -Session $Active -OnProgress $arguments.OnProgress -MaxBytes $arguments.MaxBytes
            } else {
                Save-DlHlsSegment -Playlist $media.Playlist -Path $arguments.Path -Session $Active -OnProgress $arguments.OnProgress -MaxBytes $arguments.MaxBytes
            }
        } catch {
            if ($_.Exception.Data.Contains('DlCap')) {
                Get-ChildItem -LiteralPath (Split-Path -Parent $arguments.Path) -Filter "$(Split-Path -Leaf $arguments.Path).*" |
                    Remove-Item -Force
            }
            throw
        }
    } | Out-Null
    return [pscustomobject]@{ Path = $Path; Bytes = (Get-DlFileLength -Path $Path) }
}

function ConvertTo-DlMp4 {
    <#
    .SYNOPSIS
    Remuxes a .ts file to .mp4 with ffmpeg and returns the final path; keeps the .ts when ffmpeg is missing or fails.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    try {
        $ffmpeg = Find-DlNativeTool -Name 'ffmpeg'
    } catch {
        Write-DlLog -Level INFO -Message 'ffmpeg was not found: keeping the HLS download as .ts'
        return $Path
    }
    $mp4 = [System.IO.Path]::ChangeExtension($Path, '.mp4')
    $part = "$mp4.part"
    $run = Invoke-DlNativeTool -Path $ffmpeg -ArgumentList @('-y', '-loglevel', 'error', '-i', $Path, '-c', 'copy', '-f', 'mp4', $part)
    if ($run.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $part)) {
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        Write-DlLog -Level WARN -Message "ffmpeg remux failed, keeping the .ts: $($run.StdErr.Trim())"
        return $Path
    }
    Move-Item -LiteralPath $part -Destination $mp4 -Force
    Remove-Item -LiteralPath $Path -Force
    return $mp4
}
