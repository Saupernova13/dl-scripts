# The OpenSubtitles daily download limit outlives a run (agents run dl subs once per film), and
# further attempts while over it risk an IP block, so the time of the last refusal is kept on disk.

$script:SUBS_LIMIT_HOURS = 24
$script:SUBS_LIMIT_FILE = 'opensubtitles-limit.txt'

function Get-SubsLimitPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return (Join-Path (Join-Path (Get-DlDataRoot) 'state') $script:SUBS_LIMIT_FILE)
}

function Set-SubsDownloadLimit {
    <#
    .SYNOPSIS
    Remembers that OpenSubtitles just refused a download.
    #>
    [CmdletBinding()]
    param()

    Write-DlTextFile -Path (Get-SubsLimitPath) -Content (Get-DlUtcNow).ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-SubsDownloadLimitEnd {
    <#
    .SYNOPSIS
    The UTC time the remembered limit lifts, or $null when none is in effect (no file, a garbled one, or one older than 24 hours).
    #>
    [CmdletBinding()]
    param()

    $path = Get-SubsLimitPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $null
    }
    $at = [datetime]::MinValue
    $text = ([System.IO.File]::ReadAllText($path)).Trim()
    if (-not [datetime]::TryParse($text, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$at)) {
        return $null
    }
    $end = $at.ToUniversalTime().AddHours($script:SUBS_LIMIT_HOURS)
    if ($end -gt (Get-DlUtcNow)) {
        return $end
    }
    Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue
    return $null
}
