# How long a remote file is, without downloading it.

function Get-DlRemoteLength {
    <#
    .SYNOPSIS
    Returns the length of the file a URL leads to, or $null when the server will not say.
    .DESCRIPTION
    Asks with a HEAD that follows redirects; some hosts refuse HEAD, so a Range request for the
    first byte (Content-Range: bytes 0-0/TOTAL) is the second try.
    .PARAMETER Uri
    The file's URL.
    .PARAMETER Headers
    Extra request headers (a Referer, for instance), used when no -Session is given.
    .PARAMETER Session
    An HTTP session; tests pass one on a fake handler.
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Headers = @{},
        $Session
    )

    $owned = -not $Session
    if ($owned) {
        $Session = New-DlHttpSession -Headers $Headers
    }
    try {
        foreach ($probe in @(@{ Method = 'HEAD'; Range = @{} }, @{ Method = 'GET'; Range = @{ Range = 'bytes=0-0' } })) {
            $response = $null
            try {
                $response = Send-DlRequest -Session $Session -Method $probe.Method -Uri $Uri -Headers $probe.Range -HeadersOnly
                $length = Get-DlProbedLength -Response $response -Method $probe.Method
                if ($length -gt 0) {
                    return [long]$length
                }
            } catch {
                Write-DlLog -Level DEBUG -Message "Length probe ($($probe.Method)) of $Uri failed: $($_.Exception.Message)"
            } finally {
                if ($response) {
                    $response.Dispose()
                }
            }
        }
        return $null
    } finally {
        if ($owned) {
            $Session.Client.Dispose()
        }
    }
}

function Get-DlProbedLength {
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][string]$Method
    )

    if (-not $Response.IsSuccessStatusCode) {
        return [long]0
    }
    if ($Method -eq 'HEAD') {
        $length = $Response.Content.Headers.ContentLength
        return $(if ($null -ne $length) { [long]$length } else { [long]0 })
    }
    $range = $Response.Content.Headers.ContentRange
    return $(if ($null -ne $range -and $range.HasLength) { [long]$range.Length } else { [long]0 })
}
