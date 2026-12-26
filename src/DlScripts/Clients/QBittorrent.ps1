# qBittorrent's Web API v2 (tested against 5.3), on the user's own machine. The base URL comes from the
# caller; this file knows the endpoint and what qBittorrent's answers mean.

$script:QBITTORRENT_ADD_PATH = '/api/v2/torrents/add'
$script:QBITTORRENT_REJECTED_BODY = 'Fails.'

function Get-QBittorrentSettingsPath {
    # Where qBittorrent keeps its settings: %APPDATA%\qBittorrent\qBittorrent.ini, or ~/.config/qBittorrent/qBittorrent.conf,
    # or the Flatpak's private config folder when only that one exists.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (Test-DlWindows) {
        return Join-Path $env:APPDATA 'qBittorrent\qBittorrent.ini'
    }
    $native = Join-Path (Get-DlHomeDir) '.config/qBittorrent/qBittorrent.conf'
    $flatpak = Join-Path (Get-DlHomeDir) '.var/app/org.qbittorrent.qBittorrent/config/qBittorrent/qBittorrent.conf'
    if (-not (Test-Path -LiteralPath $native -PathType Leaf) -and (Test-Path -LiteralPath $flatpak -PathType Leaf)) {
        return $flatpak
    }
    return $native
}

function Get-QBittorrentWebUiPort {
    <#
    .SYNOPSIS
    The Web UI port written in qBittorrent's settings file, or 0 when the file or the setting is missing.
    .PARAMETER SettingsPath
    The settings file; qBittorrent's own location by default.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([string]$SettingsPath = (Get-QBittorrentSettingsPath))

    if (-not (Test-Path -LiteralPath $SettingsPath -PathType Leaf)) {
        return 0
    }
    foreach ($line in [System.IO.File]::ReadAllLines($SettingsPath)) {
        if ($line -match '^\s*WebUI\\Port\s*=\s*(\d+)\s*$') {
            return [int]$Matches[1]
        }
    }
    return 0
}

function New-QBittorrentMultipart {
    <#
    .SYNOPSIS
    Builds a multipart/form-data body: the text -Field entries and one file part named torrents. Returns @{ Bytes; ContentType }.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][hashtable]$Field,
        [Parameter(Mandatory)][byte[]]$FileBytes,
        [Parameter(Mandatory)][string]$FileName
    )

    $boundary = 'dl' + [guid]::NewGuid().ToString('N')
    $crlf = "`r`n"
    $stream = New-Object System.IO.MemoryStream
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $writeText = {
        param([string]$Text)
        $bytes = $utf8.GetBytes($Text)
        $stream.Write($bytes, 0, $bytes.Length)
    }
    foreach ($name in ($Field.Keys | Sort-Object)) {
        & $writeText "--$boundary${crlf}Content-Disposition: form-data; name=`"$name`"${crlf}${crlf}$($Field[$name])${crlf}"
    }
    $safeName = $FileName -replace '["\r\n]', '_'
    & $writeText "--$boundary${crlf}Content-Disposition: form-data; name=`"torrents`"; filename=`"$safeName`"${crlf}Content-Type: application/x-bittorrent${crlf}${crlf}"
    $stream.Write($FileBytes, 0, $FileBytes.Length)
    & $writeText "${crlf}--$boundary--${crlf}"
    return @{ Bytes = $stream.ToArray(); ContentType = "multipart/form-data; boundary=$boundary" }
}

function Add-QBittorrentTorrent {
    <#
    .SYNOPSIS
    Hands a magnet link, a .torrent URL or the bytes of a .torrent file to qBittorrent, saving into -SavePath.
    .DESCRIPTION
    Throws when qBittorrent answers 403 (it wants a login: pass -Session from Connect-QBittorrent, or enable
    "Bypass authentication for clients on localhost" in its Web UI options) or answers 200 with
    the body "Fails." (it rejected the torrent). Torrent bytes are uploaded as a multipart file part.
    .PARAMETER BaseUrl
    The Web UI address, such as http://localhost:8080.
    .PARAMETER Uri
    A magnet link or the URL of a .torrent file.
    .PARAMETER TorrentBytes
    The content of a .torrent file, uploaded instead of a link.
    .PARAMETER TorrentName
    The file name sent with -TorrentBytes.
    .PARAMETER SavePath
    The folder qBittorrent saves the torrent's files into.
    .PARAMETER Category
    The qBittorrent category to file the torrent under.
    .PARAMETER Tags
    Comma-separated qBittorrent tags.
    .PARAMETER ContentLayout
    Original, Subfolder or NoSubfolder: whether the torrent's files get a folder of their own under -SavePath.
    .PARAMETER Stopped
    Add it stopped (sent as both stopped and paused, for qBittorrent 5.x and 4.x), so a file selection can be made before it starts.
    .PARAMETER Session
    The session from Connect-QBittorrent, when the Web UI needs a login.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Uri')]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory, ParameterSetName = 'Uri')][string]$Uri,
        [Parameter(Mandatory, ParameterSetName = 'File')][byte[]]$TorrentBytes,
        [Parameter(Mandatory, ParameterSetName = 'File')][string]$TorrentName,
        [Parameter(Mandatory)][string]$SavePath,
        [string]$Category,
        [string]$Tags,
        [ValidateSet('Original', 'Subfolder', 'NoSubfolder')][string]$ContentLayout,
        [switch]$Stopped,
        $Session
    )

    $form = @{ savepath = $SavePath }
    if ($PSCmdlet.ParameterSetName -eq 'Uri') { $form.urls = $Uri }
    if ($Category) { $form.category = $Category }
    if ($Tags) { $form.tags = $Tags }
    if ($ContentLayout) { $form.contentLayout = $ContentLayout }
    if ($Stopped) { $form.stopped = 'true'; $form.paused = 'true' }
    $sessionArguments = if ($Session) { @{ Session = $Session } } else { @{} }
    $endpoint = $BaseUrl.TrimEnd('/') + $script:QBITTORRENT_ADD_PATH
    try {
        if ($PSCmdlet.ParameterSetName -eq 'File') {
            $multipart = New-QBittorrentMultipart -Field $form -FileBytes $TorrentBytes -FileName $TorrentName
            $body = Invoke-DlHttp -Uri $endpoint -Method POST -BodyBytes $multipart.Bytes -ContentType $multipart.ContentType @sessionArguments
        } else {
            $body = Invoke-DlHttp -Uri $endpoint -Method POST -Form $form @sessionArguments
        }
    } catch {
        if ($_.Exception.Data.Contains('StatusCode') -and [int]$_.Exception.Data['StatusCode'] -eq 403) {
            throw "qBittorrent at $BaseUrl wants a login (give the tool a 'qbittorrent' credential, or enable 'Bypass authentication for clients on localhost' in its Web UI options, Tools > Options > Web UI)."
        }
        throw
    }
    if ([string]$body -and ([string]$body).Trim() -eq $script:QBITTORRENT_REJECTED_BODY) {
        throw "qBittorrent at $BaseUrl rejected the torrent (it answered 'Fails.')."
    }
}

function Invoke-QBittorrentApi {
    # One Web API call; returns the response text, or parsed JSON with -Json. Errors carry Data['StatusCode'].
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        [hashtable]$Form,
        [switch]$Json,
        $Session,
        [double]$TimeoutSec = 30
    )

    $arguments = @{ Uri = $BaseUrl.TrimEnd('/') + $Path; Method = $Method; TimeoutSec = $TimeoutSec }
    if ($Form) { $arguments.Form = $Form }
    if ($Session) { $arguments.Session = $Session }
    if ($Json) { $arguments.As = 'Json' }
    return (Invoke-DlHttp @arguments)
}

function Connect-QBittorrent {
    <#
    .SYNOPSIS
    Logs in to the Web UI and returns the session that carries its cookie (pass it as -Session to the other qBittorrent commands).
    .DESCRIPTION
    Needed only when the Web UI does not bypass authentication for localhost. Throws when qBittorrent refuses the credential; the password is never logged.
    .PARAMETER BaseUrl
    The Web UI address.
    .PARAMETER UserName
    The Web UI user name.
    .PARAMETER Password
    The Web UI password.
    .PARAMETER Session
    The session to log in on; a new one by default (tests pass one on a fake handler).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$UserName,
        [Parameter(Mandatory)][string]$Password,
        $Session = (New-DlHttpSession)
    )

    $session = $Session
    $answer = Invoke-QBittorrentApi -BaseUrl $BaseUrl -Path '/api/v2/auth/login' -Method POST -Session $session -TimeoutSec 8 `
        -Form @{ username = $UserName; password = $Password }
    if (([string]$answer).Trim() -ne 'Ok.') {
        throw "qBittorrent at $BaseUrl refused the login for '$UserName'."
    }
    return $session
}

function Test-QBittorrentRunning {
    <#
    .SYNOPSIS
    True when the Web UI answers its version call (a 403 counts as down: the caller has no usable login).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$BaseUrl, $Session)

    try {
        [void](Invoke-QBittorrentApi -BaseUrl $BaseUrl -Path '/api/v2/app/version' -Session $Session -TimeoutSec 5)
        return $true
    } catch {
        return $false
    }
}

function Get-QBittorrentTorrent {
    <#
    .SYNOPSIS
    The torrents qBittorrent lists for an infohash or a tag (hash, name, state, progress, size, downloaded, dlspeed, content_path, save_path ...); empty when none match.
    .PARAMETER Hash
    Torrent infohash.
    .PARAMETER Tag
    A tag the torrents were added with.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [string]$Hash,
        [string]$Tag,
        $Session
    )

    $query = if ($Hash) { "hashes=$([System.Uri]::EscapeDataString($Hash))" } elseif ($Tag) { "tag=$([System.Uri]::EscapeDataString($Tag))" } else { '' }
    $answer = Invoke-QBittorrentApi -BaseUrl $BaseUrl -Path "/api/v2/torrents/info?$query" -Json -Session $Session
    # The pipe flattens the single array Windows PowerShell 5.1 hands back as one object.
    return @($answer | ForEach-Object { $_ })
}

function Get-QBittorrentFile {
    <#
    .SYNOPSIS
    A torrent's files as name (root folder included), size, progress and priority, in the order qBittorrent numbers them for per-file priority.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash, $Session)

    $answer = Invoke-QBittorrentApi -BaseUrl $BaseUrl -Path "/api/v2/torrents/files?hash=$([System.Uri]::EscapeDataString($Hash))" -Json -Session $Session
    return @($answer | ForEach-Object { $_ })
}

function Set-QBittorrentSingleFile {
    <#
    .SYNOPSIS
    Marks every file "do not download" and then the one at -TargetIndex normal priority.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Hash,
        [Parameter(Mandatory)][int]$FileCount,
        [Parameter(Mandatory)][int]$TargetIndex,
        $Session
    )

    if ($TargetIndex -lt 0 -or $TargetIndex -ge $FileCount) {
        throw "File index $TargetIndex is outside the torrent's $FileCount files."
    }
    $path = '/api/v2/torrents/filePrio'
    [void](Invoke-QBittorrentApi -BaseUrl $BaseUrl -Path $path -Method POST -Session $Session -TimeoutSec 60 `
            -Form @{ hash = $Hash; id = ((0..($FileCount - 1)) -join '|'); priority = '0' })
    [void](Invoke-QBittorrentApi -BaseUrl $BaseUrl -Path $path -Method POST -Session $Session `
            -Form @{ hash = $Hash; id = "$TargetIndex"; priority = '1' })
}

function Invoke-QBittorrentTorrentAction {
    # Tries each endpoint in turn (qBittorrent 5.x renamed pause and resume to stop and start) until one answers.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Hash,
        [Parameter(Mandatory)][string[]]$Endpoint,
        [Parameter(Mandatory)][string]$Verb,
        $Session
    )

    foreach ($path in $Endpoint) {
        try {
            [void](Invoke-QBittorrentApi -BaseUrl $BaseUrl -Path $path -Method POST -Session $Session -Form @{ hashes = $Hash })
            return
        } catch {
            Write-DlLog -Level DEBUG -Message "qBittorrent $path failed: $($_.Exception.Message)"
        }
    }
    throw "qBittorrent would not $Verb torrent $Hash."
}

function Start-QBittorrentTorrent {
    <#
    .SYNOPSIS
    Starts a stopped torrent: /torrents/start (5.x), else /torrents/resume (4.x).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash, $Session)

    Invoke-QBittorrentTorrentAction -BaseUrl $BaseUrl -Hash $Hash -Session $Session -Verb 'start' -Endpoint '/api/v2/torrents/start', '/api/v2/torrents/resume'
}

function Stop-QBittorrentTorrent {
    <#
    .SYNOPSIS
    Stops a torrent: /torrents/stop (5.x), else /torrents/pause (4.x).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash, $Session)

    Invoke-QBittorrentTorrentAction -BaseUrl $BaseUrl -Hash $Hash -Session $Session -Verb 'stop' -Endpoint '/api/v2/torrents/stop', '/api/v2/torrents/pause'
}

function Remove-QBittorrentTorrent {
    <#
    .SYNOPSIS
    Removes a torrent entry; the downloaded files stay on disk unless -DeleteFiles.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Hash, [switch]$DeleteFiles, $Session)

    [void](Invoke-QBittorrentApi -BaseUrl $BaseUrl -Path '/api/v2/torrents/delete' -Method POST -Session $Session `
            -Form @{ hashes = $Hash; deleteFiles = $(if ($DeleteFiles) { 'true' } else { 'false' }) })
}
