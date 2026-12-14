# The one HTTP engine (ADR 0006): sessions, text/JSON/bytes requests with retries, one-hop
# redirect lookup and resumable streamed downloads, all on System.Net.Http.HttpClient.
#
# Mutable state: DL_HTTP_CACHE holds the two shared sessions, created on first use.

$script:USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36'
$script:HTTP_DEFAULT_TIMEOUT_SEC = 30
$script:HTTP_RETRY_BASE_SEC = 1
$script:HTTP_RETRY_MAX_SEC = 30
$script:HTTP_RETRY_AFTER_MAX_SEC = 60
$script:HTTP_READ_BUFFER_BYTES = 256KB
$script:HTTP_PROGRESS_INTERVAL_MS = 250
$script:HTTP_TRANSIENT_TYPES = @(
    [System.Net.Http.HttpRequestException], [System.IO.IOException], [System.Net.Sockets.SocketException],
    [System.Net.WebException], [System.TimeoutException], [System.OperationCanceledException]
)
$script:DL_HTTP_CACHE = @{ Default = $null; NoRedirect = $null }

function New-DlHttpSession {
    <#
    .SYNOPSIS
    Creates an HTTP session: a client with its own cookies and default headers.
    .DESCRIPTION
    Tests pass -Handler (an HttpMessageHandler) to replace the network. -NoRedirect makes the
    session return 3xx responses instead of following them.
    #>
    [CmdletBinding()]
    param(
        $Handler,
        [switch]$NoRedirect,
        [hashtable]$Headers = @{}
    )

    $cookies = New-Object System.Net.CookieContainer
    if (-not $Handler) {
        $Handler = New-Object System.Net.Http.HttpClientHandler
        $Handler.CookieContainer = $cookies
        $Handler.AllowAutoRedirect = (-not $NoRedirect)
        $Handler.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    }
    $client = New-Object System.Net.Http.HttpClient -ArgumentList $Handler
    $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
    [void]$client.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', $script:USER_AGENT)
    foreach ($name in $Headers.Keys) {
        [void]$client.DefaultRequestHeaders.TryAddWithoutValidation($name, [string]$Headers[$name])
    }
    return [pscustomobject]@{ PSTypeName = 'DlScripts.HttpSession'; Client = $client; Cookies = $cookies }
}

function Get-DlHttpSession {
    <#
    .SYNOPSIS
    Returns the shared cookie-free session (or the shared no-redirect one), created on first use.
    #>
    [CmdletBinding()]
    param([switch]$NoRedirect)

    $slot = if ($NoRedirect) { 'NoRedirect' } else { 'Default' }
    if (-not $script:DL_HTTP_CACHE[$slot]) {
        $script:DL_HTTP_CACHE[$slot] = New-DlHttpSession -NoRedirect:$NoRedirect
    }
    return $script:DL_HTTP_CACHE[$slot]
}

function Wait-DlDelay {
    <#
    .SYNOPSIS
    Sleeps between retries. Tests mock this.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][double]$Seconds)

    Start-Sleep -Milliseconds ([int][Math]::Ceiling($Seconds * 1000))
}

function Test-DlWrapperException {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Exception]$Exception)

    return ($Exception -is [System.Management.Automation.RuntimeException] -or $Exception -is [System.AggregateException])
}

function Get-DlRootException {
    # Method calls and task waits wrap the real error; retry decisions need the real one.
    [CmdletBinding()]
    [OutputType([System.Exception])]
    param([Parameter(Mandatory)][System.Exception]$Exception)

    while ($Exception.InnerException -and (Test-DlWrapperException -Exception $Exception)) {
        $Exception = $Exception.InnerException
    }
    return $Exception
}

function Get-DlRetryAfterDelay {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Response)

    $header = $Response.Headers.RetryAfter
    if ($null -eq $header) {
        return $null
    }
    if ($null -ne $header.Delta) {
        return [double]$header.Delta.TotalSeconds
    }
    if ($null -ne $header.Date) {
        return [Math]::Max(0, ($header.Date - [DateTimeOffset]::UtcNow).TotalSeconds)
    }
    return $null
}

function New-DlHttpStatusError {
    [CmdletBinding()]
    [OutputType([System.Exception])]
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Uri
    )

    $message = '{0} {1} returned {2} {3}' -f $Method, $Uri, [int]$Response.StatusCode, $Response.ReasonPhrase
    $exception = New-Object System.Net.Http.HttpRequestException -ArgumentList $message
    $exception.Data['StatusCode'] = [int]$Response.StatusCode
    $exception.Data['RetryAfter'] = Get-DlRetryAfterDelay -Response $Response
    return $exception
}

function Test-DlTransientError {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Exception]$Exception)

    foreach ($type in $script:HTTP_TRANSIENT_TYPES) {
        if ($Exception -is $type) {
            return $true
        }
    }
    return $false
}

function Get-DlRetryDelay {
    # Seconds to wait before retrying, or $null when the failure is not worth retrying.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Exception]$Exception,
        [Parameter(Mandatory)][int]$Attempt
    )

    if ($Exception.Data.Contains('StatusCode')) {
        $status = [int]$Exception.Data['StatusCode']
        if ($status -ne 408 -and $status -ne 429 -and $status -lt 500) {
            return $null
        }
        $retryAfter = $Exception.Data['RetryAfter']
        if ($null -ne $retryAfter) {
            return [Math]::Min([double]$retryAfter, $script:HTTP_RETRY_AFTER_MAX_SEC)
        }
    } elseif (-not (Test-DlTransientError -Exception $Exception)) {
        return $null
    }
    $backoff = $script:HTTP_RETRY_BASE_SEC * [Math]::Pow(2, $Attempt - 1)
    return [Math]::Min($backoff, $script:HTTP_RETRY_MAX_SEC)
}

function New-DlHttpRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Form,
        [string]$Body,
        [string]$ContentType,
        [hashtable]$Headers = @{}
    )

    $verb = New-Object System.Net.Http.HttpMethod -ArgumentList $Method
    $request = New-Object System.Net.Http.HttpRequestMessage -ArgumentList $verb, $Uri
    if ($Form) {
        $pairs = foreach ($key in $Form.Keys) {
            '{0}={1}' -f [uri]::EscapeDataString([string]$key), [uri]::EscapeDataString([string]$Form[$key])
        }
        $arguments = @(($pairs -join '&'), [System.Text.Encoding]::UTF8, 'application/x-www-form-urlencoded')
        $request.Content = New-Object System.Net.Http.StringContent -ArgumentList $arguments
    } elseif ($Body) {
        $arguments = @($Body, [System.Text.Encoding]::UTF8, $ContentType)
        $request.Content = New-Object System.Net.Http.StringContent -ArgumentList $arguments
    }
    foreach ($name in $Headers.Keys) {
        [void]$request.Headers.TryAddWithoutValidation($name, [string]$Headers[$name])
    }
    return $request
}

function Send-DlRequest {
    # One request, no retries. A timeout surfaces as a TimeoutException naming the request.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Form,
        [string]$Body,
        [string]$ContentType,
        [hashtable]$Headers = @{},
        [double]$TimeoutSec = $script:HTTP_DEFAULT_TIMEOUT_SEC,
        [switch]$HeadersOnly
    )

    $request = New-DlHttpRequest -Method $Method -Uri $Uri -Form $Form -Body $Body -ContentType $ContentType -Headers $Headers
    $cancellation = New-Object System.Threading.CancellationTokenSource
    $cancellation.CancelAfter([int]($TimeoutSec * 1000))
    $completion = if ($HeadersOnly) { 'ResponseHeadersRead' } else { 'ResponseContentRead' }
    try {
        return $Session.Client.SendAsync($request, [System.Net.Http.HttpCompletionOption]$completion, $cancellation.Token).GetAwaiter().GetResult()
    } catch {
        $failure = Get-DlRootException -Exception $_.Exception
        if ($failure -is [System.OperationCanceledException]) {
            throw (New-Object System.TimeoutException -ArgumentList "$Method $Uri timed out after $TimeoutSec s")
        }
        throw $failure
    } finally {
        $cancellation.Dispose()
        $request.Dispose()
    }
}

function Read-DlResponseBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][string]$As
    )

    $bytes = $Response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
    if ($As -eq 'Bytes') {
        return , $bytes
    }
    $text = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
    if ($As -eq 'Json') {
        $parsed = $text | ConvertFrom-Json
        return , $parsed
    }
    return $text
}

function Invoke-DlHttpOnce {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Form,
        [string]$Body,
        [string]$ContentType,
        [hashtable]$Headers,
        [Parameter(Mandatory)][string]$As,
        [Parameter(Mandatory)][double]$TimeoutSec
    )

    $response = Send-DlRequest -Session $Session -Method $Method -Uri $Uri -Form $Form -Body $Body -ContentType $ContentType -Headers $Headers -TimeoutSec $TimeoutSec
    try {
        if (-not $response.IsSuccessStatusCode) {
            throw (New-DlHttpStatusError -Response $response -Method $Method -Uri $Uri)
        }
        $content = Read-DlResponseBody -Response $response -As $As
        return , $content
    } finally {
        $response.Dispose()
    }
}

function Invoke-DlHttp {
    <#
    .SYNOPSIS
    Sends a GET or POST and returns the body as text, parsed JSON or bytes, retrying transient failures.
    .DESCRIPTION
    Text is decoded as UTF-8 whatever the Content-Type says. A non-success status throws an
    HttpRequestException "GET <uri> returned <code> <reason>" with the code in Data['StatusCode'].
    Network errors, timeouts, 408, 429 and 5xx are retried with exponential backoff (1, 2, 4 s
    ... capped at 30 s), honouring Retry-After (capped at 60 s).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        [hashtable]$Form,
        [string]$Body,
        [string]$ContentType = 'text/plain',
        [hashtable]$Headers = @{},
        [ValidateSet('Text', 'Json', 'Bytes')][string]$As = 'Text',
        $Session,
        [double]$TimeoutSec = $script:HTTP_DEFAULT_TIMEOUT_SEC,
        [int]$MaxAttempts = 3
    )

    if (-not $Session) {
        $Session = Get-DlHttpSession
    }
    $attempt = 0
    while ($true) {
        $attempt++
        try {
            $content = Invoke-DlHttpOnce -Session $Session -Method $Method -Uri $Uri -Form $Form -Body $Body -ContentType $ContentType -Headers $Headers -As $As -TimeoutSec $TimeoutSec
            return , $content
        } catch {
            $failure = Get-DlRootException -Exception $_.Exception
            $delay = Get-DlRetryDelay -Exception $failure -Attempt $attempt
            if ($null -eq $delay -or $attempt -ge $MaxAttempts) {
                throw $failure
            }
            Write-DlLog -Level DEBUG -Message "$Method $Uri failed ($($failure.Message)); retrying in $delay s (attempt $attempt of $MaxAttempts)."
            Wait-DlDelay -Seconds $delay
        }
    }
}

function Resolve-DlRedirect {
    <#
    .SYNOPSIS
    Returns the absolute Location of one redirect hop without following it, or $null when the URL does not redirect.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        $Session
    )

    if (-not $Session) {
        $Session = Get-DlHttpSession -NoRedirect
    }
    $response = Send-DlRequest -Session $Session -Method GET -Uri $Uri -HeadersOnly
    try {
        $status = [int]$response.StatusCode
        $location = $response.Headers.Location
        if ($status -lt 300 -or $status -ge 400 -or $null -eq $location) {
            return $null
        }
        $arguments = @([uri]$Uri, $location)
        return (New-Object System.Uri -ArgumentList $arguments).AbsoluteUri
    } finally {
        $response.Dispose()
    }
}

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
    download resumes. A finished file of the right length is left alone unless -Force is given.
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
        try {
            return (Receive-DlHttpFile -Uri $Uri -Path $Path -Session $Session -OnProgress $OnProgress -StallSec $StallSec -State $state -Force:$Force)
        } catch {
            $failure = Get-DlRootException -Exception $_.Exception
            $delay = Get-DlRetryDelay -Exception $failure -Attempt $attempt
            if ($null -eq $delay -or $attempt -ge $MaxAttempts) {
                throw $failure
            }
            Write-DlLog -Level DEBUG -Message "Download of $Uri interrupted ($($failure.Message)); resuming in $delay s (attempt $attempt of $MaxAttempts)."
            Wait-DlDelay -Seconds $delay
        }
    }
}
