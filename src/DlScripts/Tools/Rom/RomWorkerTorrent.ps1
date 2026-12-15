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
    $work = Initialize-DlDirectory -Path (Get-RomWorkDir -JobId $Job.id)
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
    if ($owned) {
        Remove-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash
    } else {
        $copy = Join-Path $work ([System.IO.Path]::GetFileName($downloaded))
        Copy-Item -LiteralPath $downloaded -Destination $copy -Force
        $downloaded = $copy
    }
    $romStepJob = $Job
    $placed = Install-RomFromDownload -DownloadedPath $downloaded -RomDest $Job.destination -WorkDir $work -NoExtract:([bool]$state.noExtract) -OnStep (Get-RomOnStep)
    if ($owned) { Remove-Item -LiteralPath ([string]$state.savePath) -Recurse -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    $reason = if ($placed) { $null } else { 'No ROM file found in the download.' }
    return @{ Installed = @($placed | Where-Object { $_ }); ManualNote = ''; SteamSync = $true; Reason = $reason }
}

function Invoke-RomTelegramJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $state = $Job.state
    $baseUrl = Get-DlQBittorrentUrl
    if (-not (Test-QBittorrentRunning -BaseUrl $baseUrl)) { throw "qBittorrent is not reachable at $baseUrl. Start it, then run: dl resume $($Job.id)" }
    $hash = [string]$state.hash
    $owned = [bool]$state.owned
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
    $work = Initialize-DlDirectory -Path (Get-RomWorkDir -JobId $Job.id)
    $romStepJob = $Job
    $mode = if ($owned) { 'move' } else { 'copy' }
    # Our own torrent is released first, while its data is still in staging, so qBittorrent never sees files vanish.
    if ($owned) {
        try { Remove-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash } catch { Write-DlLog -Level WARN -Message "Could not remove the torrent entry: $($_.Exception.Message)" }
    }
    $result = Invoke-TorrentInstall -ContentPath $content -RomDest $Job.destination -Title $Job.title -Folder ([string]$state.platform) -Mode $mode -WorkDir $work -OnStep (Get-RomOnStep)
    if ($result.Reason) { return @{ Installed = @(); ManualNote = ''; SteamSync = $false; Reason = [string]$result.Reason } }
    if ($owned) { Remove-Item -LiteralPath $content -Recurse -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    return @{ Installed = @($result.Installed); ManualNote = $result.ManualNote; SteamSync = [bool]$result.SteamSync; Reason = $null }
}
