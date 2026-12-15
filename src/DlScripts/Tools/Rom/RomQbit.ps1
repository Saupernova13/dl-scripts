# The rom tool's qBittorrent handling: handing a .torrent over without ever touching one the user already had,
# and waiting for it to finish (or stall) from inside a background job. The client (Clients/QBittorrent.ps1)
# only makes calls; the waiting and the stall rules live here.

$script:ROM_QBIT_TAG = 'dl-rom'
# States that mean a torrent has all its data (it may be seeding or paused).
$script:QBIT_DONE_STATES = @('uploading', 'stalledUP', 'queuedUP', 'forcedUP', 'pausedUP', 'stoppedUP', 'checkingUP')
# States where qBittorrent holds the torrent back (queue limit, checking, moving) rather than failing to find
# peers: they do not count towards the stall timeout.
$script:QBIT_WAITING_STATES = @('queuedDL', 'checkingDL', 'checkingResumeData', 'allocating', 'moving', 'metaDL', 'forcedMetaDL')
$script:QBIT_PAUSED_DL_STATES = @('pausedDL', 'stoppedDL')
$script:ROM_QBIT_REGISTER_SEC = 30

function Add-RomTorrent {
    <#
    .SYNOPSIS
    Adds a .torrent to qBittorrent tagged dl-rom and dl-rom-<job>, unless qBittorrent already has it.
    .DESCRIPTION
    Returns @{ Hash; AlreadyPresent }. A torrent that was already there is never re-added, so the worker
    knows it must not force-start, remove or move it. The content layout is Subfolder, so the torrent gets
    its own folder under the save path.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TorrentPath,
        [Parameter(Mandatory)][string]$SavePath,
        [Parameter(Mandatory)][string]$JobId,
        [switch]$Stopped
    )

    $bytes = [System.IO.File]::ReadAllBytes($TorrentPath)
    $hash = Get-DlTorrentInfoHash -Bytes $bytes
    $baseUrl = Get-DlQBittorrentUrl
    if (@(Get-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash).Count -gt 0) {
        return @{ Hash = $hash; AlreadyPresent = $true }
    }
    Initialize-DlDirectory -Path $SavePath | Out-Null
    $arguments = @{ BaseUrl = $baseUrl; TorrentBytes = $bytes; TorrentName = (Split-Path -Leaf $TorrentPath); SavePath = $SavePath
        Tags = "$($script:ROM_QBIT_TAG),$($script:ROM_QBIT_TAG)-$JobId"; ContentLayout = 'Subfolder'; Stopped = [bool]$Stopped }
    Add-QBittorrentTorrent @arguments
    $deadline = (Get-DlUtcNow).AddSeconds($script:ROM_QBIT_REGISTER_SEC)
    while (@(Get-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash).Count -eq 0) {
        if ((Get-DlUtcNow) -ge $deadline) { throw 'qBittorrent did not register the added torrent.' }
        Wait-DlDelay -Seconds 1
    }
    return @{ Hash = $hash; AlreadyPresent = $false }
}

function Format-RomSpan {
    [CmdletBinding()]
    [OutputType([string])]
    param([double]$Seconds)

    if ($Seconds -ge 3600) { return ('{0:N1}h' -f ($Seconds / 3600)) }
    if ($Seconds -ge 60) { return ('{0:N0}m' -f ($Seconds / 60)) }
    return ('{0:N0}s' -f $Seconds)
}

function Get-RomTorrentProbe {
    # What the wait loop looks at: the torrent, or one file of it when -FileIndex is given.
    [CmdletBinding()]
    param([string]$BaseUrl, [string]$Hash, [int]$FileIndex = -1)

    $info = @(Get-QBittorrentTorrent -BaseUrl $BaseUrl -Hash $Hash)
    if ($info.Count -eq 0) { return $null }
    $torrent = $info[0]
    $progress = [double]$torrent.progress
    $total = [long]$torrent.size
    $name = [string]$torrent.name
    if ($FileIndex -ge 0) {
        $files = @(Get-QBittorrentFile -BaseUrl $BaseUrl -Hash $Hash)
        $file = if ($FileIndex -lt $files.Count) { $files[$FileIndex] } else { $null }
        if ($file) { $progress = [double]$file.progress; $total = [long]$file.size; $name = [string]$file.name }
    }
    $bytes = [long]($progress * $total)
    if ($FileIndex -lt 0) {
        foreach ($field in 'downloaded', 'completed') {
            if ($torrent.PSObject.Properties[$field]) { $bytes = [Math]::Max($bytes, [long]$torrent.$field) }
        }
    }
    return [pscustomobject]@{
        Torrent = $torrent; State = [string]$torrent.state; Progress = $progress; Total = $total; Name = $name
        Bytes = $bytes
        Complete = ($progress -ge 1.0 -and ($FileIndex -ge 0 -or $script:QBIT_DONE_STATES -contains [string]$torrent.state))
    }
}

function Wait-RomTorrent {
    <#
    .SYNOPSIS
    Waits until a torrent (or one file of it) is complete and returns its qBittorrent record; throws on error, removal, timeout or a stall.
    .DESCRIPTION
    A stall is no growth for -StallSec; queued, checking and moving states reset that clock. The stall
    reasons start with "stalled:" so a caller can tell them from a hard failure. -OwnsTorrent starts a
    paused torrent once. -OnProgress receives ($done, $total, $name) every poll.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Hash,
        [int]$FileIndex = -1,
        [int]$TimeoutSec = 86400,
        [double]$StallSec = 3600,
        [double]$PollSec = 3,
        [switch]$OwnsTorrent,
        [scriptblock]$OnProgress
    )

    $baseUrl = Get-DlQBittorrentUrl
    $started = Get-DlUtcNow
    $lastGrowth = $started
    $lastBytes = -1.0
    $lastProgress = -1.0
    $startedOnce = $false
    $downSince = $null
    $lastState = ''
    while ($true) {
        $probe = $null
        $apiOk = $true
        try { $probe = Get-RomTorrentProbe -BaseUrl $baseUrl -Hash $Hash -FileIndex $FileIndex } catch { $apiOk = $false }
        $now = Get-DlUtcNow
        if ($apiOk) {
            $downSince = $null
            if (-not $probe) { throw "Torrent $Hash is no longer in qBittorrent (removed?); nothing to wait for." }
            if ($probe.State -in 'error', 'missingFiles') { throw "qBittorrent reported state '$($probe.State)' for the torrent." }
            if ($probe.Complete) { return $probe.Torrent }
            if (-not $startedOnce -and $OwnsTorrent -and $script:QBIT_PAUSED_DL_STATES -contains $probe.State) {
                Write-DlLog -Level INFO -Message "Torrent is $($probe.State); starting it."
                Start-QBittorrentTorrent -BaseUrl $baseUrl -Hash $Hash
            }
            $startedOnce = $true
            $lastState = $probe.State
            if ($probe.Bytes -gt $lastBytes -or $probe.Progress -gt $lastProgress -or $script:QBIT_WAITING_STATES -contains $probe.State) { $lastGrowth = $now }
            $lastBytes = [Math]::Max($lastBytes, [double]$probe.Bytes)
            $lastProgress = [Math]::Max($lastProgress, $probe.Progress)
            if ($OnProgress) { & $OnProgress $probe.Bytes $probe.Total $probe.Name }
        } elseif (-not $downSince) {
            $downSince = $now
        }
        if (($now - $started).TotalSeconds -ge $TimeoutSec) { throw "Timed out after ${TimeoutSec}s waiting for the torrent." }
        if (($now - $lastGrowth).TotalSeconds -ge $StallSec) {
            $span = Format-RomSpan -Seconds $StallSec
            if ($downSince) { throw "qBittorrent is not reachable (no answer for $span)." }
            if ($script:QBIT_PAUSED_DL_STATES -contains $lastState) { throw "stalled: the torrent is paused in qBittorrent (no progress for $span); start it there" }
            throw "stalled: no progress for $span"
        }
        Wait-DlDelay -Seconds $PollSec
    }
}
