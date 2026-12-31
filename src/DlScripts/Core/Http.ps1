# The one HTTP engine (ADR 0006): sessions, text/JSON/bytes requests with retries and one-hop
# redirect lookup, all on System.Net.Http.HttpClient. Downloads are in HttpDownload.ps1.
#
# Mutable state: DL_HTTP_CACHE holds the two shared sessions, created on first use.

$script:USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36'
$script:HTTP_DEFAULT_TIMEOUT_SEC = 30
$script:HTTP_RETRY_BASE_SEC = 1
$script:HTTP_RETRY_MAX_SEC = 30
$script:HTTP_RETRY_AFTER_MAX_SEC = 60
$script:HTTP_TRANSIENT_TYPES = @(
    [System.Net.Http.HttpRequestException], [System.IO.IOException], [System.Net.Sockets.SocketException],
    [System.Net.WebException], [System.TimeoutException], [System.OperationCanceledException]
)
$script:DL_HTTP_CACHE = @{ Default = $null; NoRedirect = $null }

function New-DlHttpClientHandler {
    <#
    .SYNOPSIS
    Creates the handler that talks to the network. Tests mock this.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Net.CookieContainer]$CookieContainer,
        [Parameter(Mandatory)][bool]$AllowRedirect
    )

    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.CookieContainer = $CookieContainer
    $handler.AllowAutoRedirect = $AllowRedirect
    $handler.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    return $handler
}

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
        $Handler = New-DlHttpClientHandler -CookieContainer $cookies -AllowRedirect (-not $NoRedirect)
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
        [byte[]]$BodyBytes,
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
    } elseif ($BodyBytes) {
        $request.Content = New-Object System.Net.Http.ByteArrayContent -ArgumentList (, $BodyBytes)
        [void]$request.Content.Headers.TryAddWithoutValidation('Content-Type', $ContentType)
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
        [byte[]]$BodyBytes,
        [string]$ContentType,
        [hashtable]$Headers = @{},
        [double]$TimeoutSec = $script:HTTP_DEFAULT_TIMEOUT_SEC,
        [switch]$HeadersOnly
    )

    $request = New-DlHttpRequest -Method $Method -Uri $Uri -Form $Form -Body $Body -BodyBytes $BodyBytes -ContentType $ContentType -Headers $Headers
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
        [byte[]]$BodyBytes,
        [string]$ContentType,
        [hashtable]$Headers,
        [Parameter(Mandatory)][string]$As,
        [Parameter(Mandatory)][double]$TimeoutSec
    )

    $response = Send-DlRequest -Session $Session -Method $Method -Uri $Uri -Form $Form -Body $Body -BodyBytes $BodyBytes -ContentType $ContentType -Headers $Headers -TimeoutSec $TimeoutSec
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
    -BodyBytes sends raw bytes as the body with -ContentType, for multipart uploads.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        [hashtable]$Form,
        [string]$Body,
        [byte[]]$BodyBytes,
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
            $content = Invoke-DlHttpOnce -Session $Session -Method $Method -Uri $Uri -Form $Form -Body $Body -BodyBytes $BodyBytes -ContentType $ContentType -Headers $Headers -As $As -TimeoutSec $TimeoutSec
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
