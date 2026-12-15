# Bencode (BitTorrent metainfo): decode, encode, and the v1 infohash over the raw info bytes.
#
# Decoded values: integer -> [long], byte string -> [byte[]] (a torrent's "pieces" is binary, so
# text is the caller's choice: ConvertFrom-DlBencodeText), list -> [object[]], dictionary ->
# [ordered] keyed by the key's text (keys are ASCII in practice; a dictionary keeps file order).

function Read-DlBencodeAt {
    # One value at $Offset. Returns Value and End (the offset just past it). Iterative, with an
    # explicit stack: a torrent holds hundreds of thousands of values and a call per value is
    # minutes of PowerShell call overhead.
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]]$Bytes, [Parameter(Mandatory)][int]$Offset)

    $length = $Bytes.Length
    $frames = New-Object System.Collections.Generic.Stack[hashtable]
    $at = $Offset
    while ($true) {
        if ($at -ge $length) {
            throw "Invalid bencode: unexpected end of data at offset $at."
        }
        $c = $Bytes[$at]
        if ($c -eq 0x65) {   # e: closes the innermost list or dictionary
            if ($frames.Count -eq 0) { throw "Invalid bencode: unexpected 'e' at offset $at." }
            $frame = $frames.Pop()
            if ($null -ne $frame.Key) { throw "Invalid bencode: dictionary key without a value before offset $at." }
            $value = if ($frame.Kind -eq 'l') { , $frame.Items.ToArray() } else { $frame.Items }
            $at++
        } elseif ($c -eq 0x6c -or $c -eq 0x64) {   # l / d: open a container
            $frame = @{ Kind = [string][char]$c; Items = $null; Key = $null }
            if ($c -eq 0x6c) { $frame.Items = New-Object System.Collections.Generic.List[object] } else { $frame.Items = [ordered]@{} }
            $frames.Push($frame)
            $at++
            continue
        } elseif ($c -eq 0x69) {   # i<digits>e
            $end = [Array]::IndexOf($Bytes, [byte]0x65, $at)
            if ($end -lt 0) { throw "Invalid bencode: unterminated integer at offset $at." }
            $number = 0L
            if (-not [long]::TryParse([System.Text.Encoding]::ASCII.GetString($Bytes, $at + 1, $end - $at - 1), [System.Globalization.NumberStyles]::AllowLeadingSign, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
                throw "Invalid bencode: bad integer at offset $at."
            }
            $value = $number
            $at = $end + 1
        } elseif ($c -ge 0x30 -and $c -le 0x39) {   # <length>:<bytes>
            $colon = [Array]::IndexOf($Bytes, [byte]0x3a, $at)
            $size = 0
            if ($colon -lt 0 -or -not [int]::TryParse([System.Text.Encoding]::ASCII.GetString($Bytes, $at, $colon - $at), [ref]$size) -or $colon + 1 + $size -gt $length) {
                throw "Invalid bencode: bad string length at offset $at."
            }
            $data = New-Object byte[] $size
            [Array]::Copy($Bytes, $colon + 1, $data, 0, $size)
            $value = $data
            $at = $colon + 1 + $size
        } else {
            throw ('Invalid bencode: unexpected byte 0x{0:x2} at offset {1}.' -f $c, $at)
        }

        # $value is complete: hand it to the enclosing container, or return it at the top.
        if ($frames.Count -eq 0) {
            return [pscustomobject]@{ Value = $value; End = $at }
        }
        $parent = $frames.Peek()
        if ($parent.Kind -eq 'l') {
            $parent.Items.Add($value)
        } elseif ($null -eq $parent.Key) {
            if ($value -isnot [byte[]]) { throw "Invalid bencode: dictionary key before offset $at is not a string." }
            $parent.Key = [System.Text.Encoding]::UTF8.GetString($value)
        } else {
            $parent.Items[$parent.Key] = $value
            $parent.Key = $null
        }
    }
}

function Get-DlBencodeEnd {
    # Offset just past the value at $Offset, without building it (a skip, for hashing a span).
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]]$Bytes, [Parameter(Mandatory)][int]$Offset)

    $depth = 0
    $at = $Offset
    $length = $Bytes.Length
    while ($true) {
        if ($at -ge $length) { throw "Invalid bencode: unexpected end of data at offset $at." }
        $c = $Bytes[$at]
        if ($c -eq 0x6c -or $c -eq 0x64) {
            $depth++
            $at++
            continue
        }
        if ($c -eq 0x65) {
            if ($depth -eq 0) { throw "Invalid bencode: unexpected 'e' at offset $at." }
            $depth--
            $at++
        } elseif ($c -eq 0x69) {
            $end = [Array]::IndexOf($Bytes, [byte]0x65, $at)
            if ($end -lt 0) { throw "Invalid bencode: unterminated integer at offset $at." }
            $at = $end + 1
        } elseif ($c -ge 0x30 -and $c -le 0x39) {
            $colon = [Array]::IndexOf($Bytes, [byte]0x3a, $at)
            $size = 0
            if ($colon -lt 0 -or -not [int]::TryParse([System.Text.Encoding]::ASCII.GetString($Bytes, $at, $colon - $at), [ref]$size) -or $colon + 1 + $size -gt $length) {
                throw "Invalid bencode: bad string length at offset $at."
            }
            $at = $colon + 1 + $size
        } else {
            throw ('Invalid bencode: unexpected byte 0x{0:x2} at offset {1}.' -f $c, $at)
        }
        if ($depth -eq 0) { return $at }
    }
}
function ConvertFrom-DlBencode {
    <#
    .SYNOPSIS
    Decodes bencoded bytes into [long], [byte[]], [object[]] and [ordered] dictionaries; throws on malformed input or trailing bytes.
    .PARAMETER Bytes
    The bencoded data, e.g. the bytes of a .torrent file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]]$Bytes)

    $result = Read-DlBencodeAt -Bytes $Bytes -Offset 0
    if ($result.End -ne $Bytes.Length) {
        throw "Invalid bencode: $($Bytes.Length - $result.End) trailing byte(s) after the value."
    }
    return , $result.Value
}

function ConvertFrom-DlBencodeText {
    <#
    .SYNOPSIS
    A bencoded byte string as UTF-8 text (invalid sequences become U+FFFD).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowNull()]$Value)

    if ($Value -is [byte[]]) { return [System.Text.Encoding]::UTF8.GetString($Value) }
    return [string]$Value
}

function ConvertTo-DlBencode {
    <#
    .SYNOPSIS
    Encodes integers, strings, byte arrays, lists and dictionaries as bencode bytes; dictionary keys are written in sorted order, as the format requires.
    .PARAMETER Value
    [long]/[int] -> integer, [string] -> UTF-8 byte string, [byte[]] -> byte string, array -> list, dictionary -> dictionary.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param([Parameter(Mandatory)][AllowEmptyString()][AllowEmptyCollection()]$Value)

    $stream = New-Object System.IO.MemoryStream
    try {
        Write-DlBencodeValue -Stream $stream -Value $Value
        return , $stream.ToArray()
    } finally {
        $stream.Dispose()
    }
}

function Write-DlBencodeValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Stream, [AllowEmptyString()][AllowEmptyCollection()]$Value)

    $ascii = [System.Text.Encoding]::ASCII
    if ($Value -is [byte[]] -or $Value -is [string]) {
        $data = if ($Value -is [string]) { , [System.Text.Encoding]::UTF8.GetBytes($Value) } else { , $Value }
        $prefix = $ascii.GetBytes("$($data.Length):")
        $Stream.Write($prefix, 0, $prefix.Length)
        $Stream.Write($data, 0, $data.Length)
    } elseif ($Value -is [int] -or $Value -is [long]) {
        $text = $ascii.GetBytes("i$([long]$Value)e")
        $Stream.Write($text, 0, $text.Length)
    } elseif ($Value -is [System.Collections.IDictionary]) {
        $Stream.WriteByte(0x64)
        $keys = [string[]]@($Value.Keys)
        [Array]::Sort($keys, [System.StringComparer]::Ordinal)
        foreach ($key in $keys) {
            Write-DlBencodeValue -Stream $Stream -Value ([string]$key)
            Write-DlBencodeValue -Stream $Stream -Value $Value[$key]
        }
        $Stream.WriteByte(0x65)
    } elseif ($Value -is [System.Collections.IEnumerable]) {
        $Stream.WriteByte(0x6c)
        foreach ($item in $Value) { Write-DlBencodeValue -Stream $Stream -Value $item }
        $Stream.WriteByte(0x65)
    } else {
        throw "Cannot bencode a value of type $($Value.GetType().Name)."
    }
}

function Get-DlTorrentInfoHash {
    <#
    .SYNOPSIS
    The v1 infohash of a .torrent: lowercase hex SHA-1 over the raw bytes of its top-level "info" value, as qBittorrent identifies the torrent.
    .PARAMETER Bytes
    The bytes of the .torrent file.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][byte[]]$Bytes)

    if ($Bytes.Length -lt 2 -or $Bytes[0] -ne 0x64) {
        throw 'Not a valid .torrent: it is not a bencoded dictionary.'
    }
    $at = 1
    while ($at -lt $Bytes.Length -and $Bytes[$at] -ne 0x65) {
        $keyEnd = Get-DlBencodeEnd -Bytes $Bytes -Offset $at
        $valueEnd = Get-DlBencodeEnd -Bytes $Bytes -Offset $keyEnd
        $key = [System.Text.Encoding]::UTF8.GetString($Bytes, $at, $keyEnd - $at)
        if ($key -match '^\d+:info$') {
            $sha = [System.Security.Cryptography.SHA1]::Create()
            try { $digest = $sha.ComputeHash($Bytes, $keyEnd, $valueEnd - $keyEnd) } finally { $sha.Dispose() }
            return (($digest | ForEach-Object { $_.ToString('x2') }) -join '')
        }
        $at = $valueEnd
    }
    throw 'Not a valid .torrent: no info dictionary.'
}
