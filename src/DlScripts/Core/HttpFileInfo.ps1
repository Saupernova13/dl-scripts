# What a link leads to (name, size, type), read from the response headers without downloading the body.

function Get-DlHeaderValue {
    # The raw first value of a content header. Enumerating the headers keeps values .NET could not parse
    # (an unquoted file name with spaces), which the typed properties drop.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][string]$Name
    )

    foreach ($header in $Response.Content.Headers) {
        if ($header.Key -eq $Name) {
            return [string]@($header.Value)[0]
        }
    }
    return ''
}

function Get-DlDispositionName {
    # filename*=UTF-8''... beats filename="..." beats filename=...; only the leaf, as a name may hold a path.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Disposition)

    $name = ''
    $star = [regex]::Match($Disposition, "filename\*\s*=\s*[^']*'[^']*'([^;]+)", 'IgnoreCase')
    $quoted = [regex]::Match($Disposition, 'filename\s*=\s*"([^"]*)"', 'IgnoreCase')
    $plain = [regex]::Match($Disposition, 'filename\s*=\s*([^";]+)', 'IgnoreCase')
    if ($star.Success) {
        $name = [uri]::UnescapeDataString($star.Groups[1].Value.Trim())
    } elseif ($quoted.Success) {
        $name = $quoted.Groups[1].Value
    } elseif ($plain.Success) {
        $name = $plain.Groups[1].Value.Trim()
    }
    return @($name -split '[/\\]')[-1]
}

function Get-DlRemoteFile {
    <#
    .SYNOPSIS
    Reads the name, size and type of the file a URL leads to, following redirects.
    .DESCRIPTION
    One GET that stops at the headers (some hosts refuse HEAD). Name comes from Content-Disposition, else
    from the last path segment of the final address; it is '' when neither has one. Length is 0 when unknown.
    A non-success status throws.
    .PARAMETER Uri
    The link.
    .PARAMETER Session
    An HTTP session; tests pass one on a fake handler.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        $Session
    )

    if (-not $Session) {
        $Session = Get-DlHttpSession
    }
    $response = Send-DlRequest -Session $Session -Method GET -Uri $Uri -HeadersOnly
    try {
        if (-not $response.IsSuccessStatusCode) {
            throw (New-DlHttpStatusError -Response $response -Method GET -Uri $Uri)
        }
        $disposition = Get-DlHeaderValue -Response $response -Name 'Content-Disposition'
        $name = Get-DlDispositionName -Disposition $disposition
        if (-not $name) {
            $name = [uri]::UnescapeDataString(@($response.RequestMessage.RequestUri.AbsolutePath -split '/')[-1])
        }
        $length = $response.Content.Headers.ContentLength
        $type = $response.Content.Headers.ContentType
        return [pscustomobject]@{
            Name         = $name
            Length       = $(if ($null -ne $length) { [long]$length } else { [long]0 })
            ContentType  = $(if ($null -ne $type) { [string]$type.MediaType } else { '' })
            IsAttachment = $disposition -match '^\s*attachment'
        }
    } finally {
        $response.Dispose()
    }
}
