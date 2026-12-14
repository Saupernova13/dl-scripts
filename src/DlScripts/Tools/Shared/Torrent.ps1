# The one place a tool hands a torrent to qBittorrent: tv, movie, anime, game and manga all call it.

Register-DlConfigDefaults -Section 'qbittorrent' -Values @{ url = 'http://localhost:8080' }

function Add-DlTorrent {
    <#
    .SYNOPSIS
    Queues a torrent in qBittorrent, saving into -SavePath, and returns the queued result.
    .DESCRIPTION
    Reads qbittorrent.url from config, creates the save folder, then adds the torrent. The result's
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

    $baseUrl = [string](Get-DlConfig -Section 'qbittorrent').url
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
