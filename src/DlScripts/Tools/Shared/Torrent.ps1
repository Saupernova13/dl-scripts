# The one place a tool hands a torrent to qBittorrent: tv, movie, anime, game and manga all call it.

# An empty url means "ask qBittorrent": the Web UI port from its own settings, else 8080.
Register-DlConfigDefaults -Section 'qbittorrent' -Values @{ url = '' }

function Get-DlQBittorrentUrl {
    <#
    .SYNOPSIS
    The qBittorrent Web UI address: qbittorrent.url when set, else http://localhost:<port from qBittorrent's settings>, else port 8080.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $configured = [string](Get-DlConfig -Section 'qbittorrent').url
    if ($configured) {
        return $configured
    }
    $port = Get-QBittorrentWebUiPort
    if ($port -le 0) {
        $port = 8080
    }
    return "http://localhost:$port"
}

function Add-DlTorrent {
    <#
    .SYNOPSIS
    Queues a torrent in qBittorrent, saving into -SavePath, and returns the queued result.
    .DESCRIPTION
    Reads the qBittorrent address (Get-DlQBittorrentUrl), creates the save folder, then adds the torrent. The result's
    destination is the save path; -Data adds more fields (seeders, size...) to the result.
    .PARAMETER Tool
    The command name the result belongs to.
    .PARAMETER Title
    What the result calls the torrent.
    .PARAMETER Uri
    A magnet link or the URL of a .torrent file.
    .PARAMETER TorrentBytes
    The content of a .torrent file, uploaded instead of a link.
    .PARAMETER TorrentName
    The file name sent with -TorrentBytes.
    .PARAMETER SavePath
    The folder qBittorrent saves into; created when missing.
    .PARAMETER ContentLayout
    qBittorrent's content layout (Original, Subfolder, NoSubfolder); left to qBittorrent's setting when empty.
    .PARAMETER Data
    Extra result fields.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Uri')]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory, ParameterSetName = 'Uri')][string]$Uri,
        [Parameter(Mandatory, ParameterSetName = 'File')][byte[]]$TorrentBytes,
        [Parameter(Mandatory, ParameterSetName = 'File')][string]$TorrentName,
        [Parameter(Mandatory)][string]$SavePath,
        [ValidateSet('', 'Original', 'Subfolder', 'NoSubfolder')][string]$ContentLayout = '',
        [hashtable]$Data = @{}
    )

    $baseUrl = Get-DlQBittorrentUrl
    Initialize-DlDirectory -Path $SavePath | Out-Null
    $options = @{}
    if ($ContentLayout) { $options.ContentLayout = $ContentLayout }
    if ($PSCmdlet.ParameterSetName -eq 'File') {
        Add-QBittorrentTorrent -BaseUrl $baseUrl -TorrentBytes $TorrentBytes -TorrentName $TorrentName -SavePath $SavePath @options
    } else {
        Add-QBittorrentTorrent -BaseUrl $baseUrl -Uri $Uri -SavePath $SavePath @options
    }
    Write-DlLog -Level SUCCESS -Message "Added to qBittorrent: $Title"
    $fields = @{ destination = $SavePath }
    foreach ($key in $Data.Keys) {
        $fields[$key] = $Data[$key]
    }
    return (New-DlResult -Tool $Tool -Status queued -Title $Title -Message "Added to qBittorrent at ${baseUrl}: $Title" -Data $fields)
}
