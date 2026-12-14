# qBittorrent's Web API v2 (tested against 5.3), on the user's own machine. The base URL comes from the
# caller; this file knows the endpoint and what qBittorrent's answers mean.

$script:QBITTORRENT_ADD_PATH = '/api/v2/torrents/add'
$script:QBITTORRENT_REJECTED_BODY = 'Fails.'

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
    Throws when qBittorrent answers 403 (it wants a login, which is not supported yet: enable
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
        [ValidateSet('Original', 'Subfolder', 'NoSubfolder')][string]$ContentLayout
    )

    $form = @{ savepath = $SavePath }
    if ($PSCmdlet.ParameterSetName -eq 'Uri') { $form.urls = $Uri }
    if ($Category) { $form.category = $Category }
    if ($Tags) { $form.tags = $Tags }
    if ($ContentLayout) { $form.contentLayout = $ContentLayout }
    $endpoint = $BaseUrl.TrimEnd('/') + $script:QBITTORRENT_ADD_PATH
    try {
        if ($PSCmdlet.ParameterSetName -eq 'File') {
            $multipart = New-QBittorrentMultipart -Field $form -FileBytes $TorrentBytes -FileName $TorrentName
            $body = Invoke-DlHttp -Uri $endpoint -Method POST -BodyBytes $multipart.Bytes -ContentType $multipart.ContentType
        } else {
            $body = Invoke-DlHttp -Uri $endpoint -Method POST -Form $form
        }
    } catch {
        if ($_.Exception.Data.Contains('StatusCode') -and [int]$_.Exception.Data['StatusCode'] -eq 403) {
            throw "qBittorrent at $BaseUrl wants a login. Enable 'Bypass authentication for clients on localhost' in its Web UI options (Tools > Options > Web UI)."
        }
        throw
    }
    if ([string]$body -and ([string]$body).Trim() -eq $script:QBITTORRENT_REJECTED_BODY) {
        throw "qBittorrent at $BaseUrl rejected the torrent (it answered 'Fails.')."
    }
}
