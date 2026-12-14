# Resumable streamed downloads (ADR 0006) on the HTTP engine in Http.ps1: a .part file continued
# with Range requests, a stall guard, and a length check before the file appears.

$script:HTTP_READ_BUFFER_BYTES = 256KB
$script:HTTP_PROGRESS_INTERVAL_MS = 250

function Get-DlResponseTotal {
    # The full file length: from Content-Range, else Content-Length plus what was already on disk.
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][long]$Have
    )

    $range = $Response.Content.Headers.ContentRange
    if ($null -ne $range -and $range.HasLength) {
        return [long]$range.Length
    }
    $length = $Response.Content.Headers.ContentLength
    if ($null -eq $length) {
        return [long]0
    }
    return [long]$length + $Have
}

function Copy-DlStreamGuarded {
    # Copies until the source ends. A read that returns nothing for StallSec seconds throws.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Source,
        [Parameter(Mandatory)]$Target,
        [Parameter(Mandatory)][long]$Offset,
        [Parameter(Mandatory)][long]$Total,
        [Parameter(Mandatory)][double]$StallSec,
        [scriptblock]$OnProgress
    )

    $buffer = New-Object byte[] $script:HTTP_READ_BUFFER_BYTES
    $stallMs = [int]($StallSec * 1000)
    $done = $Offset
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $lastReport = 0
    while ($true) {
        $read = $Source.ReadAsync($buffer, 0, $buffer.Length)
        if ([System.Threading.Tasks.Task]::WaitAny([System.Threading.Tasks.Task[]]@($read), $stallMs) -lt 0) {
            throw (New-Object System.TimeoutException -ArgumentList "Download stalled: no data for $StallSec s.")
        }
        $count = $read.GetAwaiter().GetResult()
        if ($count -eq 0) {
            break
        }
        $Target.Write($buffer, 0, $count)
        $done += $count
        if ($OnProgress -and ($clock.ElapsedMilliseconds - $lastReport) -ge $script:HTTP_PROGRESS_INTERVAL_MS) {
            & $OnProgress $done $Total
            $lastReport = $clock.ElapsedMilliseconds
        }
    }
    if ($OnProgress) {
        & $OnProgress $done $Total
    }
}

function Write-DlResponseBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][string]$Part,
        [Parameter(Mandatory)][long]$Have,
        [Parameter(Mandatory)][long]$Total,
        [Parameter(Mandatory)][double]$StallSec,
        [scriptblock]$OnProgress,
        [switch]$Append
    )

    $mode = if ($Append) { [System.IO.FileMode]::Append } else { [System.IO.FileMode]::Create }
    $offset = if ($Append) { $Have } else { [long]0 }
    $source = $Response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $arguments = @($Part, $mode, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
    $target = New-Object System.IO.FileStream -ArgumentList $arguments
    try {
        Copy-DlStreamGuarded -Source $source -Target $target -Offset $offset -Total $Total -StallSec $StallSec -OnProgress $OnProgress
    } finally {
        $target.Dispose()
        $source.Dispose()
    }
}

function New-DlDownloadResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][long]$Bytes,
        [Parameter(Mandatory)][bool]$Resumed
    )

    return [pscustomobject]@{ PSTypeName = 'DlScripts.DownloadedFile'; Path = $Path; Bytes = $Bytes; Resumed = $Resumed }
}

function Complete-DlDownload {
    # Checks the .part against the expected length and only then renames it to the final path.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Part,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][long]$Total,
        [Parameter(Mandatory)][bool]$Resumed
    )

    $length = Get-DlFileLength -Path $Part
    if ($Total -gt 0 -and $length -ne $Total) {
        if ($length -gt $Total) {
            Remove-Item -LiteralPath $Part -Force
        }
        throw (New-Object System.IO.IOException -ArgumentList "Download ended at $length of $Total bytes.")
    }
    Move-Item -LiteralPath $Part -Destination $Path -Force
    return (New-DlDownloadResult -Path $Path -Bytes $length -Resumed $Resumed)
}

function Complete-DlRangeRefusal {
    # A 416 on a resume means the .part is already complete, or stale and must be thrown away.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][string]$Part,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][long]$Have
    )

    $range = $Response.Content.Headers.ContentRange
    $total = if ($null -ne $range -and $range.HasLength) { [long]$range.Length } else { [long]0 }
    if ($total -eq $Have) {
        return (Complete-DlDownload -Part $Part -Path $Path -Total $total -Resumed $true)
    }
    Remove-Item -LiteralPath $Part -Force
    throw (New-Object System.IO.IOException -ArgumentList "Range bytes=$Have- was refused for a file of $total bytes; restarting.")
}

function Receive-DlHttpFile {
    # One download attempt: continue the .part when there is one.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Session,
        [scriptblock]$OnProgress,
        [Parameter(Mandatory)][double]$StallSec,
        [Parameter(Mandatory)][hashtable]$State,
        [switch]$Force
    )

    $part = "$Path.part"
    $have = Get-DlFileLength -Path $part
    $headers = @{}
    if ($have -gt 0) {
        $headers['Range'] = "bytes=$have-"
    }
    $response = Send-DlRequest -Session $Session -Method GET -Uri $Uri -Headers $headers -HeadersOnly
    try {
        if ($have -gt 0 -and [int]$response.StatusCode -eq 416) {
            return (Complete-DlRangeRefusal -Response $response -Part $part -Path $Path -Have $have)
        }
        if (-not $response.IsSuccessStatusCode) {
            throw (New-DlHttpStatusError -Response $response -Method GET -Uri $Uri)
        }
        $append = ($have -gt 0 -and [int]$response.StatusCode -eq 206)
        $total = Get-DlResponseTotal -Response $response -Have $(if ($append) { $have } else { [long]0 })
        $existing = Get-DlFileLength -Path $Path
        if (-not $Force -and $total -gt 0 -and $existing -eq $total) {
            return (New-DlDownloadResult -Path $Path -Bytes $existing -Resumed $false)
        }
        if ($append) {
            $State.Resumed = $true
        }
        Write-DlResponseBody -Response $response -Part $part -Have $have -Total $total -StallSec $StallSec -OnProgress $OnProgress -Append:$append
        return (Complete-DlDownload -Part $part -Path $Path -Total $total -Resumed $State.Resumed)
    } finally {
        $response.Dispose()
    }
}

function Save-DlHttpFile {
    <#
    .SYNOPSIS
    Downloads a file to -Path, resuming a partial download and checking the length before it appears.
    .DESCRIPTION
    Writes <Path>.part and renames it only when its length matches the server's total. A .part
    from an earlier run is continued with a Range request; a server that answers 200 instead
    restarts from zero. A read that returns nothing for -StallSec seconds is abandoned and the
    download resumes. MaxAttempts counts consecutive failures that wrote nothing: an attempt that
    added bytes to the .part starts the count again. A finished file of the right length is left alone unless -Force is given.
    -OnProgress is called as { param($done, $total) } at most about four times a second.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$Path,
        $Session,
        [scriptblock]$OnProgress,
        [double]$StallSec = 60,
        [int]$MaxAttempts = 5,
        [switch]$Force
    )

    if (-not $Session) {
        $Session = Get-DlHttpSession
    }
    Initialize-DlDirectory -Path (Split-Path -Parent $Path) | Out-Null
    $state = @{ Resumed = $false }
    $attempt = 0
    while ($true) {
        $attempt++
        $before = Get-DlFileLength -Path "$Path.part"
        try {
            return (Receive-DlHttpFile -Uri $Uri -Path $Path -Session $Session -OnProgress $OnProgress -StallSec $StallSec -State $state -Force:$Force)
        } catch {
            $failure = Get-DlRootException -Exception $_.Exception
            $delay = Get-DlRetryDelay -Exception $failure -Attempt $attempt
            $progressed = (Get-DlFileLength -Path "$Path.part") -gt $before
            if ($null -eq $delay -or ($attempt -ge $MaxAttempts -and -not $progressed)) {
                throw $failure
            }
            if ($progressed) {
                $attempt = 0
            }
            Write-DlLog -Level DEBUG -Message "Download of $Uri interrupted ($($failure.Message)); resuming in $delay s (attempt $attempt of $MaxAttempts)."
            Wait-DlDelay -Seconds $delay
        }
    }
}
