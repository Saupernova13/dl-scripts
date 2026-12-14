# kisskh subtitles: fetching a track and decrypting it to plain SRT. The ciphers' keys are in the
# constants block at the top of KissKH.ps1.

function Get-KissKHSubtitleExtension {
    # The extension of a subtitle src, ignoring any query or fragment, lowercased, without the dot.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Src = '')

    $path = ($Src -split '[?#]')[0]
    $name = ($path -split '[\\/]')[-1]
    $dot = $name.LastIndexOf('.')
    if ($dot -lt 0) {
        return ''
    }
    return $name.Substring($dot + 1).ToLowerInvariant()
}

function Get-KissKHSubtitleCipher {
    # The @{ Key; Iv } for an extension, or $null for plain .srt.
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Extension = '')

    if ($Extension -eq 'srt') {
        return $null
    }
    if ($script:KISSKH_SUB_KEYS.ContainsKey($Extension)) {
        return $script:KISSKH_SUB_KEYS[$Extension]
    }
    return $script:KISSKH_SUB_KEYS['default']
}

function ConvertFrom-KissKHCipherText {
    # Decrypts one base64 cue text; throws when it is not valid base64 or the padding is wrong.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Vector
    )

    $cipher = [System.Convert]::FromBase64String($Text.Trim())
    $aes = [System.Security.Cryptography.Aes]::Create()
    try {
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
        $aes.Key = [System.Text.Encoding]::UTF8.GetBytes($Key)
        $aes.IV = [System.Text.Encoding]::UTF8.GetBytes($Vector)
        $plain = $aes.CreateDecryptor().TransformFinalBlock($cipher, 0, $cipher.Length)
    } finally {
        $aes.Dispose()
    }
    return ([System.Text.Encoding]::UTF8.GetString($plain)).TrimEnd([char]0)
}

function ConvertFrom-KissKHCueText {
    # One cue's text lines to decrypted text: the whole text with newlines removed first, then line by line, then the original untouched (the site does the same with try/catch).
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string[]]$Line,
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Vector
    )

    try {
        return (ConvertFrom-KissKHCipherText -Text ($Line -join '') -Key $Key -Vector $Vector)
    } catch {
        Write-DlLog -Level DEBUG -Message "Cue is not one ciphertext: $($_.Exception.Message)"
    }
    try {
        $decrypted = foreach ($part in $Line) {
            ConvertFrom-KissKHCipherText -Text $part -Key $Key -Vector $Vector
        }
        return ($decrypted -join "`n")
    } catch {
        Write-DlLog -Level DEBUG -Message "Cue lines are not ciphertext: $($_.Exception.Message)"
    }
    return ($Line -join "`n")
}

function ConvertFrom-KissKHSubtitle {
    <#
    .SYNOPSIS
    Turns a subtitle file body into plain SRT text; -Extension is the src extension, and .srt is returned as is.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [AllowEmptyString()][string]$Extension = ''
    )

    $cipher = Get-KissKHSubtitleCipher -Extension $Extension
    if (-not $cipher) {
        return $Text
    }
    $normal = $Text.TrimStart([char]0xFEFF) -replace "`r`n?", "`n"
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($block in ($normal -split "`n{2,}")) {
        if (-not $block.Trim()) {
            continue
        }
        $lines = $block -split "`n"
        $timeIndex = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '-->') {
                $timeIndex = $i
                break
            }
        }
        if ($timeIndex -lt 0 -or $timeIndex -eq ($lines.Count - 1)) {
            $out.Add($block)
            continue
        }
        $head = $lines[0..$timeIndex]
        $body = @($lines[($timeIndex + 1)..($lines.Count - 1)] | Where-Object { $_.Trim() })
        $decrypted = (ConvertFrom-KissKHCueText -Line $body -Key $cipher.Key -Vector $cipher.Iv) -replace "`r`n?", "`n"
        $out.Add((($head -join "`n") + "`n" + $decrypted))
    }
    return (($out -join "`n`n") + "`n")
}

function Get-KissKHSubtitle {
    <#
    .SYNOPSIS
    Downloads one subtitle track and returns it as plain SRT text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Track,
        [string]$BaseUrl
    )

    $src = [string]$Track.src
    $raw = Get-KissKHText -Uri $src -BaseUrl $BaseUrl
    return (ConvertFrom-KissKHSubtitle -Text $raw -Extension (Get-KissKHSubtitleExtension -Src $src))
}
