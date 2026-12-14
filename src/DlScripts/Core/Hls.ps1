# HLS as a protocol: reading master and media playlists, byte ranges, AES-128 keys and decrypting a
# segment. Pure parsing and crypto; fetching and saving are in HlsDownload.ps1, on the HTTP engine.

function Resolve-DlHlsUri {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Reference
    )

    return (New-Object System.Uri ((New-Object System.Uri $Base), $Reference)).AbsoluteUri
}

function ConvertFrom-DlHlsAttribute {
    # KEY=VALUE,KEY="VALUE" attribute list to a hashtable (keys uppercased, quotes stripped).
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $attributes = @{}
    foreach ($match in [regex]::Matches($Text, '([A-Za-z0-9-]+)=("[^"]*"|[^,]*)')) {
        $attributes[$match.Groups[1].Value.ToUpperInvariant()] = $match.Groups[2].Value.Trim('"')
    }
    return $attributes
}

function Get-DlHlsBestVariant {
    <#
    .SYNOPSIS
    Returns the URL of the highest-BANDWIDTH variant of a master playlist, or $null when the text is already a media playlist.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][string]$BaseUri
    )

    $lines = @($Text -split "`r?`n" | ForEach-Object { $_.Trim() })
    $best = $null
    $bestBandwidth = -1L
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if (-not $lines[$i].StartsWith('#EXT-X-STREAM-INF:')) {
            continue
        }
        $attributes = ConvertFrom-DlHlsAttribute -Text $lines[$i].Substring('#EXT-X-STREAM-INF:'.Length)
        $bandwidth = 0L
        if ($attributes.ContainsKey('BANDWIDTH')) {
            [void][long]::TryParse($attributes['BANDWIDTH'], [ref]$bandwidth)
        }
        for ($j = $i + 1; $j -lt $lines.Count; $j++) {
            if ($lines[$j] -and -not $lines[$j].StartsWith('#')) {
                if ($bandwidth -gt $bestBandwidth) {
                    $bestBandwidth = $bandwidth
                    $best = Resolve-DlHlsUri -Base $BaseUri -Reference $lines[$j]
                }
                break
            }
        }
    }
    return $best
}

function Get-DlHlsIvBytes {
    <#
    .SYNOPSIS
    Returns the 16-byte IV: the playlist's 0x... value left-padded, else the media sequence as a big-endian 128-bit number.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][AllowNull()][string]$IvText,
        [long]$Sequence
    )

    $iv = New-Object byte[] 16
    if ($IvText) {
        $hex = ($IvText -replace '^0[xX]', '')
        if ($hex.Length % 2) {
            $hex = "0$hex"
        }
        $hex = $hex.PadLeft(32, '0')
        if ($hex.Length -gt 32) {
            $hex = $hex.Substring($hex.Length - 32)
        }
        for ($i = 0; $i -lt 16; $i++) {
            $iv[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16)
        }
        return , $iv
    }
    for ($i = 15; $i -ge 8; $i--) {
        $iv[$i] = [byte]($Sequence -band 0xFF)
        $Sequence = $Sequence -shr 8
    }
    return , $iv
}

function ConvertFrom-DlHlsByteRange {
    # "<len>[@<offset>]" of EXT-X-BYTERANGE; a missing offset continues from -PreviousEnd.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Text,
        [long]$PreviousEnd = 0
    )

    $parts = $Text.Trim().Trim('"').Split('@')
    $length = [long]$parts[0]
    $start = $PreviousEnd
    if ($parts.Count -gt 1 -and $parts[1]) {
        $start = [long]$parts[1]
    }
    return [pscustomobject]@{ Start = $start; Length = $length; End = ($start + $length - 1) }
}

function Get-DlHlsRangeHeader {
    # The Range header value of a segment's byte range, or $null for a whole URI.
    [CmdletBinding()]
    param($Range)

    if (-not $Range) {
        return $null
    }
    return ('bytes={0}-{1}' -f $Range.Start, $Range.End)
}

function ConvertTo-DlHlsKey {
    # An EXT-X-KEY attribute list to @{ Uri; IvText }, $null for METHOD=NONE; anything but AES-128 throws.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$BaseUri
    )

    $attributes = ConvertFrom-DlHlsAttribute -Text $Text
    if ($attributes['METHOD'] -eq 'NONE') {
        return $null
    }
    if ($attributes['METHOD'] -ne 'AES-128' -or -not $attributes.ContainsKey('URI')) {
        throw "Unsupported HLS encryption: $($attributes['METHOD'])"
    }
    $iv = $null
    if ($attributes.ContainsKey('IV')) {
        $iv = $attributes['IV']
    }
    return [pscustomobject]@{ Uri = (Resolve-DlHlsUri -Base $BaseUri -Reference $attributes['URI']); IvText = $iv }
}

function Read-DlHlsMediaPlaylist {
    <#
    .SYNOPSIS
    Parses a media playlist into @{ Map; Segments } where each segment has Uri, Sequence, Key and Range.
    .DESCRIPTION
    Key is $null (clear) or @{ Uri; IvText } for METHOD=AES-128 and applies to every segment after
    it until the next EXT-X-KEY. Range is $null (the whole URI) or @{ Start; Length; End } from
    EXT-X-BYTERANGE; ignoring it would make every segment fetch the whole file it is cut from.
    Map is the init segment URL or $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][string]$BaseUri
    )

    $sequence = 0L
    $key = $null
    $map = $null
    $range = $null
    $segments = @()
    $lastEnd = @{}
    foreach ($raw in ($Text -split "`r?`n")) {
        $line = $raw.Trim()
        if (-not $line) {
            continue
        }
        if ($line.StartsWith('#EXT-X-MEDIA-SEQUENCE:')) {
            $sequence = [long]$line.Substring('#EXT-X-MEDIA-SEQUENCE:'.Length).Trim()
        } elseif ($line.StartsWith('#EXT-X-BYTERANGE:')) {
            $range = $line.Substring('#EXT-X-BYTERANGE:'.Length).Trim()
        } elseif ($line.StartsWith('#EXT-X-KEY:')) {
            $key = ConvertTo-DlHlsKey -Text $line.Substring('#EXT-X-KEY:'.Length) -BaseUri $BaseUri
        } elseif ($line.StartsWith('#EXT-X-MAP:')) {
            $attributes = ConvertFrom-DlHlsAttribute -Text $line.Substring('#EXT-X-MAP:'.Length)
            if ($attributes.ContainsKey('URI')) {
                $map = Resolve-DlHlsUri -Base $BaseUri -Reference $attributes['URI']
            }
        } elseif (-not $line.StartsWith('#')) {
            $uri = Resolve-DlHlsUri -Base $BaseUri -Reference $line
            $cut = $null
            if ($range) {
                $previous = 0L
                if ($lastEnd.ContainsKey($uri)) {
                    $previous = [long]$lastEnd[$uri]
                }
                $cut = ConvertFrom-DlHlsByteRange -Text $range -PreviousEnd $previous
                $lastEnd[$uri] = $cut.End + 1
                $range = $null
            }
            $segments += [pscustomobject]@{ Uri = $uri; Sequence = $sequence; Key = $key; Range = $cut }
            $sequence++
        }
    }
    return [pscustomobject]@{ Map = $map; Segments = @($segments) }
}

function Get-DlHlsWholeFile {
    <#
    .SYNOPSIS
    Returns the whole files a playlist is cut from, in order as @{ Uri; Length }, or $null when it is not just byte ranges of whole files.
    .DESCRIPTION
    Each URI must be one run of ranges contiguous from 0, unencrypted, with no init segment. Each
    file can then be downloaded whole and resumably instead of range by range. KissKH serves a long
    episode as one or two such files; a plain single-file playlist is the one-entry case.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Playlist)

    $segments = @($Playlist.Segments)
    if ($segments.Count -eq 0 -or $Playlist.Map) {
        return $null
    }
    $files = @()
    $seen = @{}
    $current = $null
    $expected = 0L
    foreach ($segment in $segments) {
        if ($segment.Key -or -not $segment.Range) {
            return $null
        }
        if (-not $current -or $segment.Uri -ne $current.Uri) {
            if ($seen.ContainsKey($segment.Uri)) {
                return $null
            }
            $seen[$segment.Uri] = $true
            $current = [pscustomobject]@{ Uri = $segment.Uri; Length = 0L }
            $files += $current
            $expected = 0L
        }
        if ($segment.Range.Start -ne $expected) {
            return $null
        }
        $expected = $segment.Range.End + 1
        $current.Length = $expected
    }
    return $files
}

function ConvertFrom-DlHlsSegment {
    <#
    .SYNOPSIS
    Decrypts one AES-128-CBC (PKCS7) segment.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][byte[]]$Data,
        [Parameter(Mandatory)][byte[]]$Key,
        [Parameter(Mandatory)][byte[]]$Vector
    )

    $aes = [System.Security.Cryptography.Aes]::Create()
    try {
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
        $aes.Key = $Key
        $aes.IV = $Vector
        return , ($aes.CreateDecryptor().TransformFinalBlock($Data, 0, $Data.Length))
    } finally {
        $aes.Dispose()
    }
}
