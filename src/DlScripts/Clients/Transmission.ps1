# Transmission's RPC (4.x): one JSON POST per call. The base URL comes from the caller; this file knows the
# session id dance and what Transmission's answers mean. No login.
#
# Mutable state: TRANSMISSION_SESSION_IDS caches the session id per base URL.

$script:TRANSMISSION_RPC_PATH = '/transmission/rpc'
$script:TRANSMISSION_ID_HEADER = 'X-Transmission-Session-Id'
$script:TRANSMISSION_SESSION_IDS = @{}
$script:TRANSMISSION_TORRENT_FIELDS = @(
    'hashString', 'name', 'status', 'percentDone', 'leftUntilDone', 'sizeWhenDone', 'haveValid', 'haveUnchecked',
    'rateDownload', 'peersConnected', 'error', 'errorString', 'files'
)

function Invoke-TransmissionRpc {
    <#
    .SYNOPSIS
    Calls one RPC method and returns its "arguments"; throws on any result other than "success".
    .DESCRIPTION
    Without a valid session id Transmission answers 409 and names the id in a response header; the call is
    repeated once with it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Method,
        [hashtable]$Arguments = @{},
        [double]$TimeoutSec = 30
    )

    $uri = $BaseUrl.TrimEnd('/') + $script:TRANSMISSION_RPC_PATH
    $body = @{ method = $Method; arguments = $Arguments } | ConvertTo-Json -Depth 5 -Compress
    foreach ($attempt in 1, 2) {
        $headers = @{}
        if ($script:TRANSMISSION_SESSION_IDS[$BaseUrl]) { $headers[$script:TRANSMISSION_ID_HEADER] = $script:TRANSMISSION_SESSION_IDS[$BaseUrl] }
        $response = Send-DlRequest -Session (Get-DlHttpSession) -Method POST -Uri $uri -Body $body -ContentType 'application/json' -Headers $headers -TimeoutSec $TimeoutSec
        try {
            if ([int]$response.StatusCode -eq 409 -and $attempt -eq 1) {
                $script:TRANSMISSION_SESSION_IDS[$BaseUrl] = @($response.Headers.GetValues($script:TRANSMISSION_ID_HEADER))[0]
                continue
            }
            if (-not $response.IsSuccessStatusCode) { throw (New-DlHttpStatusError -Response $response -Method POST -Uri $uri) }
            $answer = Read-DlResponseBody -Response $response -As Json
        } finally {
            $response.Dispose()
        }
        if ($answer.result -ne 'success') { throw "Transmission refused ${Method}: $($answer.result)" }
        return $answer.arguments
    }
}

function Add-TransmissionTorrent {
    <#
    .SYNOPSIS
    Adds a .torrent paused; returns @{ Hash; Name; AlreadyPresent } (a torrent already there is left as it is).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][byte[]]$TorrentBytes,
        [Parameter(Mandatory)][string]$DownloadDir
    )

    $answer = Invoke-TransmissionRpc -BaseUrl $BaseUrl -Method 'torrent-add' -TimeoutSec 60 `
        -Arguments @{ metainfo = [System.Convert]::ToBase64String($TorrentBytes); 'download-dir' = $DownloadDir; paused = $true }
    $present = [bool]$answer.PSObject.Properties['torrent-duplicate']
    $torrent = if ($present) { $answer.'torrent-duplicate' } else { $answer.'torrent-added' }
    return @{ Hash = [string]$torrent.hashString; Name = [string]$torrent.name; AlreadyPresent = $present }
}

function Get-TransmissionTorrent {
    # The torrent with this infohash, or $null when it is not there.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash)

    $answer = Invoke-TransmissionRpc -BaseUrl $BaseUrl -Method 'torrent-get' -Arguments @{ ids = @($Hash); fields = $script:TRANSMISSION_TORRENT_FIELDS }
    return (@($answer.torrents) | Select-Object -First 1)
}

function Stop-TransmissionTorrent {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash)

    [void](Invoke-TransmissionRpc -BaseUrl $BaseUrl -Method 'torrent-stop' -Arguments @{ ids = @($Hash) })
}

function Start-TransmissionTorrent {
    # Start now: past the queue limit.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash)

    [void](Invoke-TransmissionRpc -BaseUrl $BaseUrl -Method 'torrent-start-now' -Arguments @{ ids = @($Hash) })
}

function Test-TransmissionTorrent {
    # Asks for the local data to be verified; it runs after the call returns.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash)

    [void](Invoke-TransmissionRpc -BaseUrl $BaseUrl -Method 'torrent-verify' -Arguments @{ ids = @($Hash) })
}

function Rename-TransmissionPath {
    # Renames one file or folder of a torrent; -Path is inside the torrent, -Name the new last part.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Hash,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )

    [void](Invoke-TransmissionRpc -BaseUrl $BaseUrl -Method 'torrent-rename-path' -Arguments @{ ids = @($Hash); path = $Path; name = $Name })
}

function Remove-TransmissionTorrent {
    # Removes the torrent and its data. A big one can go unanswered: that is not a failure, so poll until it is gone.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash)

    try {
        [void](Invoke-TransmissionRpc -BaseUrl $BaseUrl -Method 'torrent-remove' -Arguments @{ ids = @($Hash); 'delete-local-data' = $true } -TimeoutSec 90)
    } catch [System.TimeoutException] {
        Write-DlLog -Level DEBUG -Message "No answer yet to the removal of ${Hash}: $($_.Exception.Message)"
    }
}

function Get-TransmissionFreeSpace {
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Path)

    return [long](Invoke-TransmissionRpc -BaseUrl $BaseUrl -Method 'free-space' -Arguments @{ path = $Path }).'size-bytes'
}
