# dl pause and dl remove for rom jobs (the Control function the rom command registers). The rule of
# RomWorkerTorrent.ps1 holds here too: a torrent qBittorrent already had is never stopped or removed;
# only a torrent the job added (state.owned) is touched. The save path is shared by every job of a
# platform, so only what is strictly inside it is ever deleted.

function Get-RomOwnedHash {
    # The infohash of the torrent this job added to qBittorrent, or '' when it owns none.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Job)

    $hash = [string](Get-DlJobStateValue -Job $Job -Name 'hash' -Default '')
    if ($hash -and [bool](Get-DlJobStateValue -Job $Job -Name 'owned' -Default $false)) {
        return $hash
    }
    return ''
}

function Assert-RomCanStop {
    # Throws when stopping the job now would do harm: killing the filing step can leave half a game in the
    # library, killing the Steam step can leave Steam closed or the Deck stuck in desktop mode, and an owned
    # torrent cannot be stopped while qBittorrent is down.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $running = @('pending', 'running') -contains (Get-DlJobEffectiveStatus -Job $Job)
    if ($running -and $script:ROM_UNSTOPPABLE_STEPS -contains (Get-DlJobStateValue -Job $Job -Name 'step' -Default '')) {
        throw 'The ROM is downloaded and is being put in place or added to Steam. Wait a minute, then try again.'
    }
    if (Get-RomOwnedHash -Job $Job) {
        $baseUrl = Get-DlQBittorrentUrl
        if (-not (Test-QBittorrentRunning -BaseUrl $baseUrl)) {
            throw "qBittorrent is not reachable at $baseUrl, so this ROM's torrent could not be stopped. Start qBittorrent, then try again."
        }
    }
}

function Remove-RomJobFile {
    # The torrent the job added, with its files (staging data only), or its leftover content when the entry is gone; then the working folder.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $hash = Get-RomOwnedHash -Job $Job
    if ($hash) {
        $baseUrl = Get-DlQBittorrentUrl
        $content = [string](Get-DlJobStateValue -Job $Job -Name 'contentPath' -Default '')
        $savePath = [string](Get-DlJobStateValue -Job $Job -Name 'savePath' -Default '')
        if (@(Get-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash).Count -gt 0) {
            Remove-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash -DeleteFiles
        } elseif ($content -and $savePath -and (Test-DlPathInside -Path $content -Root $savePath)) {
            Remove-Item -LiteralPath $content -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-Item -LiteralPath (Get-RomWorkDir -Job $Job) -Recurse -Force -ErrorAction SilentlyContinue
}

function Invoke-RomPs5Control {
    # dl pause and dl remove for a PS5 job: only its torrent on the console, never qBittorrent or a folder here.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][string]$Action)

    $link = @{ Address = ''; Url = ''; Hash = [string](Get-DlJobStateValue -Job $Job -Name 'ps5Hash' -Default ''); Missed = $false }
    if ($Action -eq 'check') {
        $running = @('pending', 'running') -contains (Get-DlJobEffectiveStatus -Job $Job)
        if ($running -and @('installing', 'filing', 'cleaning up') -contains (Get-DlJobStateValue -Job $Job -Name 'step' -Default '')) {
            throw 'The game is being installed on the PS5 or its download cleared away. Wait a few minutes, then try again.'
        }
    }
    if (-not $link.Hash) { return }
    Import-DlPs5Tools
    Connect-RomPs5 -Link $link
    if ($Action -eq 'pause') { Stop-TransmissionTorrent -BaseUrl $link.Url -Hash $link.Hash }
    if ($Action -eq 'remove' -and (Get-TransmissionTorrent -BaseUrl $link.Url -Hash $link.Hash)) {
        Remove-TransmissionTorrent -BaseUrl $link.Url -Hash $link.Hash
    }
}

function Invoke-DlRomControl {
    <#
    .SYNOPSIS
    dl pause and dl remove for a rom job: pause stops the torrent the job added; remove deletes it with its files and the working folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][ValidateSet('check', 'pause', 'remove')][string]$Action
    )

    if ((Get-DlJobStateValue -Job $Job -Name 'kind' -Default '') -eq 'ps5') {
        Invoke-RomPs5Control -Job $Job -Action $Action
        return
    }
    switch ($Action) {
        'check' { Assert-RomCanStop -Job $Job }
        'pause' {
            $hash = Get-RomOwnedHash -Job $Job
            if ($hash) { Stop-QBittorrentTorrent -BaseUrl (Get-DlQBittorrentUrl) -Hash $hash }
        }
        'remove' { Remove-RomJobFile -Job $Job }
    }
}
