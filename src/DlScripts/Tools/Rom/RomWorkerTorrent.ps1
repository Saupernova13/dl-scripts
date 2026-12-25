# The torrent halves of the rom worker: one file of the PS2 archive, and a Telegram bot's torrent.
#
# The rule for both: a torrent qBittorrent already had is never re-added, started, stopped or removed, and
# its files are copied rather than moved. A torrent the job added is tagged dl-rom, recorded as owned in
# the job (so a resume knows it is ours), and removed once filed. Waiting and stall rules: RomQbit.ps1.

function Get-RomWaitOptions {
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$TimeoutSec, [double]$StallSec = 3600)

    return @{ TimeoutSec = $TimeoutSec; StallSec = $StallSec; PollSec = 3 }
}

function Get-RomProgressBlock {
    # A progress callback for Wait-RomTorrent. Plain, not a closure: it finds $romProgressJob in the caller's scope.
    [CmdletBinding()]
    param()

    return { param($done, $total, $name) Update-DlJobProgress -Job $romProgressJob -Done $done -Total $total -Current $name }
}

function Invoke-RomPs2Job {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $state = $Job.state
    $baseUrl = Get-DlQBittorrentUrl
    if (-not (Test-QBittorrentRunning -BaseUrl $baseUrl)) { throw "qBittorrent is not reachable at $baseUrl. Start it, then run: dl resume $($Job.id)" }
    $work = Initialize-DlDirectory -Path (Get-RomWorkDir -Job $Job)
    $hash = [string]$state.hash
    $existing = @(Get-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash)
    $owned = [bool]$state.owned
    if ($existing.Count -eq 0) {
        $added = Add-RomTorrent -TorrentPath ([string]$state.torrentFile) -SavePath ([string]$state.savePath) -JobId $Job.id -Stopped
        $owned = -not $added.AlreadyPresent
        $state.owned = $owned
        Save-DlJob -Job $Job
    }
    $files = @(Get-QBittorrentFile -BaseUrl $baseUrl -Hash $hash)
    if ($files.Count -eq 0) { throw "qBittorrent returned no file list for $hash." }
    $index = [int]$state.fileIndex
    $exact = for ($i = 0; $i -lt $files.Count; $i++) { if ([string]$files[$i].name -eq [string]$state.filePath) { $i; break } }
    if ($null -ne $exact) { $index = [int]$exact }
    if ($owned) {
        Set-QBittorrentSingleFile -BaseUrl $baseUrl -Hash $hash -FileCount $files.Count -TargetIndex $index
        Start-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash
    } elseif ([int]$files[$index].priority -eq 0) {
        # The user's own torrent: ask for the one file, leave every other setting as it is.
        [void](Invoke-QBittorrentApi -BaseUrl $baseUrl -Path '/api/v2/torrents/filePrio' -Method POST -Form @{ hash = $hash; id = "$index"; priority = '1' })
    }
    $romProgressJob = $Job
    $wait = Get-RomWaitOptions -TimeoutSec ([int](Get-DlConfig -Section 'rom').ps2TorrentTimeoutSec)
    $torrent = Wait-RomTorrent -Hash $hash -FileIndex $index -OwnsTorrent:$owned -OnProgress (Get-RomProgressBlock) @wait
    $downloaded = Join-Path ([string]$torrent.save_path) ([string]$files[$index].name)
    if ($owned) { Remove-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash }
    $romStepJob = $Job
    $result = Invoke-RomInstall -ContentPath $downloaded -RomDest $Job.destination -Title ([System.IO.Path]::GetFileNameWithoutExtension($downloaded)) -Folder ([string]$state.platform) `
        -Mode $(if ($owned) { 'move' } else { 'copy' }) -WorkDir $work -NoExtract:([bool]$state.noExtract) -OnStep (Get-RomOnStep)
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    # A failed install deletes nothing: dl resume adds the torrent again and it finds its data.
    if ($result.Reason) { return @{ Installed = @(); ManualNote = ''; SteamSync = $false; Reason = [string]$result.Reason } }
    $left = ''
    # The torrent's own top folder, not the save path every torrent of ours shares.
    if ($owned) { $left = Remove-RomLeftover -Path (Join-Path ([string]$torrent.save_path) (([string]$files[$index].name -split '[\\/]')[0])) }
    return @{ Installed = @($result.Installed); ManualNote = (Join-RomNote -Note @([string]$result.ManualNote, $left)); SteamSync = [bool]$result.SteamSync; Reason = $null }
}

function Invoke-RomTelegramJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $state = $Job.state
    $baseUrl = Get-DlQBittorrentUrl
    if (-not (Test-QBittorrentRunning -BaseUrl $baseUrl)) { throw "qBittorrent is not reachable at $baseUrl. Start it, then run: dl resume $($Job.id)" }
    $hash = [string]$state.hash
    $owned = [bool]$state.owned
    $content = ''
    # After a failed install our torrent's entry is gone and only its data is left: install from there, no waiting.
    if ($owned -and $state.PSObject.Properties['contentPath'] -and $state.contentPath -and (Test-Path -LiteralPath ([string]$state.contentPath))) {
        $content = [string]$state.contentPath
    } else {
        $config = Get-DlConfig -Section 'rom'
        $romProgressJob = $Job
        $wait = Get-RomWaitOptions -TimeoutSec ([int]$config.telegramTorrentTimeoutSec) -StallSec ([double]$config.telegramStallTimeoutSec)
        $torrent = Wait-RomTorrent -Hash $hash -OwnsTorrent:$owned -OnProgress (Get-RomProgressBlock) @wait
        $content = [string]$torrent.content_path
        $save = [string]$torrent.save_path
        # Without a folder of its own the content is the save path itself, and filing it would move everything beside it.
        if (-not $content -or $content.TrimEnd('\', '/') -eq $save.TrimEnd('\', '/')) {
            return @{ Installed = @(); ManualNote = ''; SteamSync = $false; Reason = "The torrent has no folder of its own under $save; left in place." }
        }
        # Our own torrent is released first, while its data is still in staging, so qBittorrent never sees files vanish.
        if ($owned) {
            Add-Member -InputObject $state -NotePropertyName contentPath -NotePropertyValue $content -Force
            Save-DlJob -Job $Job
            try { Remove-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash } catch { Write-DlLog -Level WARN -Message "Could not remove the torrent entry: $($_.Exception.Message)" }
        }
    }
    $work = Initialize-DlDirectory -Path (Get-RomWorkDir -Job $Job)
    $romStepJob = $Job
    $result = Invoke-RomInstall -ContentPath $content -RomDest $Job.destination -Title $Job.title -Folder ([string]$state.platform) `
        -Mode $(if ($owned) { 'move' } else { 'copy' }) -WorkDir $work -NoExtract:([bool]$state.noExtract) -OnStep (Get-RomOnStep)
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    if ($result.Reason) { return @{ Installed = @(); ManualNote = ''; SteamSync = $false; Reason = [string]$result.Reason } }
    $left = if ($owned) { Remove-RomLeftover -Path $content } else { '' }
    return @{ Installed = @($result.Installed); ManualNote = (Join-RomNote -Note @([string]$result.ManualNote, $left)); SteamSync = [bool]$result.SteamSync; Reason = $null }
}
