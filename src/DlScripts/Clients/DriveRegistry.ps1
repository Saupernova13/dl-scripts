# The drive registry: the user's own service that knows which connected drive should hold which
# media type. It is a client like any website, so it takes its URL as a parameter.

$script:DRIVE_REGISTRY_TIMEOUT_SEC = 3

function Test-DriveRegistryUnreachable {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Exception]$Exception)

    $noAnswer = $Exception -is [System.Net.Http.HttpRequestException] -and -not $Exception.Data.Contains('StatusCode')
    return ($noAnswer -or $Exception -is [System.TimeoutException])
}

function Get-DriveRegistryPath {
    <#
    .SYNOPSIS
    Asks the drive registry which folder should hold a media type; $null when it is not running or has no drive for it.
    .DESCRIPTION
    Calls GET <BaseUrl>/resolve?media=<Media> once with a short timeout. A connection failure or
    timeout returns $null; an HTTP error status throws.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Media
    )

    $uri = '{0}/resolve?media={1}' -f $BaseUrl.TrimEnd('/'), [uri]::EscapeDataString($Media)
    try {
        $response = Invoke-DlHttp -Uri $uri -As Json -TimeoutSec $script:DRIVE_REGISTRY_TIMEOUT_SEC -MaxAttempts 1
    } catch {
        if (-not (Test-DriveRegistryUnreachable -Exception $_.Exception)) {
            throw
        }
        Write-DlLog -Level DEBUG -Message "Drive registry is not reachable at $BaseUrl ($($_.Exception.Message))."
        return $null
    }
    if ($null -eq $response -or -not $response.PSObject.Properties['pick'] -or -not $response.pick) {
        Write-DlLog -Level DEBUG -Message "Drive registry has no drive for '$Media'."
        return $null
    }
    return [string]$response.pick.absPath
}
