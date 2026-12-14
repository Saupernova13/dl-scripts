# qBittorrent's Web API v2 (tested against 5.3), on the user's own machine. The base URL comes from the
# caller; this file knows the endpoint and what qBittorrent's answers mean.

$script:QBITTORRENT_ADD_PATH = '/api/v2/torrents/add'
$script:QBITTORRENT_REJECTED_BODY = 'Fails.'

function Add-QBittorrentTorrent {
    <#
    .SYNOPSIS
    Hands a magnet link or .torrent URL to qBittorrent, saving into -SavePath.
    .DESCRIPTION
    Throws when qBittorrent answers 403 (it wants a login, which is not supported yet: enable
    "Bypass authentication for clients on localhost" in its Web UI options) or answers 200 with
    the body "Fails." (it rejected the torrent). Uploading .torrent file bytes is not supported.
    .PARAMETER BaseUrl
    The Web UI address, such as http://localhost:8080.
    .PARAMETER Uri
    A magnet link or the URL of a .torrent file.
    .PARAMETER SavePath
    The folder qBittorrent saves the torrent's files into.
    .PARAMETER Category
    The qBittorrent category to file the torrent under.
    .PARAMETER Tags
    Comma-separated qBittorrent tags.
    .PARAMETER ContentLayout
    Original, Subfolder or NoSubfolder: whether the torrent's files get a folder of their own under -SavePath.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$SavePath,
        [string]$Category,
        [string]$Tags,
        [ValidateSet('Original', 'Subfolder', 'NoSubfolder')][string]$ContentLayout
    )

    $form = @{ urls = $Uri; savepath = $SavePath }
    if ($Category) { $form.category = $Category }
    if ($Tags) { $form.tags = $Tags }
    if ($ContentLayout) { $form.contentLayout = $ContentLayout }
    $endpoint = $BaseUrl.TrimEnd('/') + $script:QBITTORRENT_ADD_PATH
    try {
        $body = Invoke-DlHttp -Uri $endpoint -Method POST -Form $form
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
