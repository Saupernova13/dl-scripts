# kisskh: search, drama and episode lookup, the signed stream request and subtitle track lists.
# Subtitle decryption is in KissKHSubtitle.ps1. Which drama matches a title, which episodes to
# take and where files go are the tv tool's. Upkeep notes: docs/sources/kisskh.md.

# --- Site constants -----------------------------------------------------------
# Every value the kkey signing depends on lives in this block and nowhere else. They come from
# kisskh's common.js and its player chunk, and must be refreshed when the site bumps appVer (a
# stale set makes the stream and subtitle routes answer with an empty or error body).
$script:KISSKH_APP_VER = '2.8.10'
$script:KISSKH_PLATFORM_VER = '4830201'
$script:KISSKH_APP_NAME = 'kisskh'
$script:KISSKH_MARKER = 'mg3c3b04ba'
$script:KISSKH_GUID_VIDEO = '62f176f3bb1b5b8e70e39932ad34a0c7'
$script:KISSKH_GUID_SUB = 'VgV52sWhwvBSf8BsM3BRY9weWiiCbtGp'
# AES-128 key and IV words of the kkey cipher, as the signed int32 words the site's JS uses.
$script:KISSKH_KKEY_KEY_WORDS = @(0x4f6bdaa3L, -0x61d07350L, 0x7f5e722dL, -0x61210cecL)
$script:KISSKH_KKEY_IV_WORDS = @(0x01504af3L, 0x56e619cfL, 0x2e42bba6L, -0x73c08f07L)
# Subtitle cipher sets, picked by the file extension of the track's src. Anything that is not
# .srt (plain), .txt or .txt1 uses the default set.
$script:KISSKH_SUB_KEYS = @{
    'txt'     = @{ Key = '8056483646328763'; Iv = '6852612370185273' }
    'txt1'    = @{ Key = 'AmSmZVcH93UQUezi'; Iv = 'ReBKWW8cqdjPEnF6' }
    'default' = @{ Key = 'sWODXX04QRTkHdlZ'; Iv = '8pwhapJeC4hrS9hO' }
}
# --- end of site constants ----------------------------------------------------

$script:KISSKH_DEFAULT_BASE = 'https://kisskh.co'

function Get-KissKHBaseUrl {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$BaseUrl)

    if (-not $BaseUrl) {
        $BaseUrl = $script:KISSKH_DEFAULT_BASE
    }
    return $BaseUrl.TrimEnd('/')
}

function Get-KissKHHeader {
    # The headers every KissKH request (pages, playlists, video) carries: the site as Referer.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string]$BaseUrl)

    return @{ Referer = ((Get-KissKHBaseUrl -BaseUrl $BaseUrl) + '/') }
}

function Get-KissKHText {
    # The stream route answers with Content-Type image/png although the body is JSON; the HTTP engine decodes bytes as UTF-8 whatever the type says.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [string]$BaseUrl
    )

    return (Invoke-DlHttp -Uri $Uri -Headers (Get-KissKHHeader -BaseUrl $BaseUrl))
}

function ConvertFrom-KissKHJsonList {
    # JSON array text to an array of its elements; foreach because Windows PowerShell emits a parsed array as one object.
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = '')

    $items = @()
    if (-not $Text.Trim()) {
        return $items
    }
    foreach ($item in ($Text | ConvertFrom-Json)) {
        $items += $item
    }
    return $items
}

function ConvertTo-KissKHInt32 {
    # Wraps a value to a signed int32, as JS's `| 0` does.
    [CmdletBinding()]
    param([Parameter(Mandatory)][long]$Value)

    $wrapped = $Value -band 0xFFFFFFFFL
    if ($wrapped -ge 0x80000000L) {
        $wrapped -= 0x100000000L
    }
    return $wrapped
}

function Get-KissKHHash {
    # JS: h = (h << 5) - h + charCode. ONLY the shift truncates to int32; the subtraction and addition do not, so the result exceeds int32 range.
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][string]$Text)

    [long]$hash = 0
    foreach ($character in $Text.ToCharArray()) {
        $shifted = ConvertTo-KissKHInt32 -Value ((ConvertTo-KissKHInt32 -Value $hash) -shl 5)
        $hash = $shifted - $hash + [int]$character
    }
    return $hash
}

function ConvertTo-KissKHWordBytes {
    # Big-endian bytes of signed int32 words.
    [CmdletBinding()]
    param([Parameter(Mandatory)][long[]]$Words)

    $bytes = New-Object byte[] ($Words.Count * 4)
    for ($i = 0; $i -lt $Words.Count; $i++) {
        $word = $Words[$i] -band 0xFFFFFFFFL
        $bytes[$i * 4] = [byte](($word -shr 24) -band 0xFF)
        $bytes[$i * 4 + 1] = [byte](($word -shr 16) -band 0xFF)
        $bytes[$i * 4 + 2] = [byte](($word -shr 8) -band 0xFF)
        $bytes[$i * 4 + 3] = [byte]($word -band 0xFF)
    }
    return , $bytes
}

function Get-KissKHKkeyPlaintext {
    # The text that gets encrypted: the hash of the pipe-joined parts, inserted at index 1.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][long]$EpisodeId,
        [Parameter(Mandatory)][string]$Guid
    )

    $app = $script:KISSKH_APP_NAME
    $parts = New-Object 'System.Collections.Generic.List[string]'
    $parts.AddRange([string[]]@('', "$EpisodeId", '', $script:KISSKH_MARKER, $script:KISSKH_APP_VER,
            $Guid, $script:KISSKH_PLATFORM_VER, $app, $app, $app, $app, $app, $app, '00', ''))
    $parts.Insert(1, [string](Get-KissKHHash -Text ($parts -join '|')))
    return ($parts -join '|')
}

function New-KissKHKkey {
    # AES-128-CBC/PKCS7 over the ASCII plaintext, as UPPERCASE hex.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][long]$EpisodeId,
        [Parameter(Mandatory)][string]$Guid
    )

    $plain = [System.Text.Encoding]::GetEncoding(28591).GetBytes((Get-KissKHKkeyPlaintext -EpisodeId $EpisodeId -Guid $Guid))
    $aes = [System.Security.Cryptography.Aes]::Create()
    try {
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
        $aes.Key = ConvertTo-KissKHWordBytes -Words $script:KISSKH_KKEY_KEY_WORDS
        $aes.IV = ConvertTo-KissKHWordBytes -Words $script:KISSKH_KKEY_IV_WORDS
        $cipher = $aes.CreateEncryptor().TransformFinalBlock($plain, 0, $plain.Length)
    } finally {
        $aes.Dispose()
    }
    return (($cipher | ForEach-Object { $_.ToString('X2') }) -join '')
}

function Search-KissKH {
    <#
    .SYNOPSIS
    Searches dramas by title and returns the result rows (id, title, episodesCount...) in the site's order.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [string]$BaseUrl
    )

    $base = Get-KissKHBaseUrl -BaseUrl $BaseUrl
    $text = Get-KissKHText -Uri "$base/api/DramaList/Search?q=$([uri]::EscapeDataString($Query))&type=0" -BaseUrl $base
    return (ConvertFrom-KissKHJsonList -Text $text)
}

function Get-KissKHDrama {
    <#
    .SYNOPSIS
    Reads a drama: title, country, status and its episodes (id, number).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][long]$Id,
        [string]$BaseUrl
    )

    $base = Get-KissKHBaseUrl -BaseUrl $BaseUrl
    return (Get-KissKHText -Uri "$base/api/DramaList/Drama/${Id}?isq=false" -BaseUrl $base | ConvertFrom-Json)
}

function Get-KissKHVideoUrlFromJson {
    # The video URL of a stream response body; $null when the episode is not released yet (empty Video, or a tickcounter placeholder).
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = '')

    if (-not $Text) {
        return $null
    }
    $url = [string](($Text | ConvertFrom-Json).Video)
    if (-not $url -or $url -match 'tickcounter') {
        return $null
    }
    return $url
}

function Get-KissKHStreamUrl {
    <#
    .SYNOPSIS
    Returns the signed, IP-locked stream URL of an episode, or $null when it is not released. Fetch it just before downloading.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][long]$EpisodeId,
        [string]$BaseUrl
    )

    $base = Get-KissKHBaseUrl -BaseUrl $BaseUrl
    $kkey = New-KissKHKkey -EpisodeId $EpisodeId -Guid $script:KISSKH_GUID_VIDEO
    $text = Get-KissKHText -Uri "$base/api/DramaList/Episode/$EpisodeId.png?err=false&ts=null&time=null&kkey=$kkey" -BaseUrl $base
    return (Get-KissKHVideoUrlFromJson -Text $text)
}

function Get-KissKHSubtitleTrack {
    <#
    .SYNOPSIS
    Lists an episode's subtitle tracks (land = language code, src = URL).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][long]$EpisodeId,
        [string]$BaseUrl
    )

    $base = Get-KissKHBaseUrl -BaseUrl $BaseUrl
    $kkey = New-KissKHKkey -EpisodeId $EpisodeId -Guid $script:KISSKH_GUID_SUB
    return (ConvertFrom-KissKHJsonList -Text (Get-KissKHText -Uri "$base/api/Sub/${EpisodeId}?kkey=$kkey" -BaseUrl $base))
}
