# The worker of a dl rom --to ps5 job: wait for the console's download, verify it, install or file the game,
# then delete the download from the console. Every step is resumable.

$script:ROM_PS5_POLL_SEC = 10
$script:ROM_PS5_KICK_SEC = 600
$script:ROM_PS5_VERIFY_SEEN_SEC = 30
$script:ROM_PS5_VERIFY_ROUNDS = 5
$script:ROM_PS5_REMOVE_WAIT_SEC = 300

function New-RomPs5Link {
    # Where the console answers and which torrent is meant; Missed records that it stopped answering.
    [CmdletBinding()]
    param([string]$Hash = '')

    return @{ Address = ''; Url = ''; Hash = $Hash; Missed = $false }
}

function Connect-RomPs5 {
    # Fills in the console's address on the link when it has none; throws when none answers.
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Link)

    if ($Link.Address) { return }
    $address = Get-DlPs5Address
    if (-not $address) { throw 'The PS5 does not answer. Turn it on and check that Transmission runs.' }
    $Link.Url = Get-DlPs5TransmissionUrl -Address $address
    $Link.Address = $address
}

function Read-RomPs5Torrent {
    # @{ Answered; Torrent }. No answer drops the address, so the next call looks for the console again.
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Link)

    try {
        Connect-RomPs5 -Link $Link
        return @{ Answered = $true; Torrent = (Get-TransmissionTorrent -BaseUrl $Link.Url -Hash $Link.Hash) }
    } catch {
        Write-DlLog -Level DEBUG -Message "PS5: $($_.Exception.Message)"
        $Link.Address = ''
        $Link.Missed = $true
        return @{ Answered = $false; Torrent = $null }
    }
}

function Restart-RomPs5Torrent {
    # Starts it (-Stop: stops it first, which shakes loose a download with no peers). A lost call is made up later.
    [CmdletBinding()]
    param([hashtable]$Link, [switch]$Stop)

    try {
        if ($Stop) { Stop-TransmissionTorrent -BaseUrl $Link.Url -Hash $Link.Hash }
        Start-TransmissionTorrent -BaseUrl $Link.Url -Hash $Link.Hash
    } catch {
        Write-DlLog -Level DEBUG -Message "Could not start the download: $($_.Exception.Message)"
    }
}

function Wait-RomPs5State {
    # Polls until the function -Until names says the torrent is there (-With holds its other arguments),
    # and returns it. Throws when it is gone, has a local error, or the console does not answer for rom.telegramTorrentTimeoutSec.
    [CmdletBinding()]
    param($Job, [hashtable]$Link, [string]$Until, [hashtable]$With = @{})

    $patience = [int](Get-DlConfig -Section 'rom').telegramTorrentTimeoutSec
    $heard = Get-DlUtcNow
    while ($true) {
        $read = Read-RomPs5Torrent -Link $Link
        $now = Get-DlUtcNow
        if ($read.Answered) {
            $heard = $now
            $torrent = $read.Torrent
            if (-not $torrent) { throw 'The download is no longer on the PS5 (removed there?).' }
            # 1 and 2 are tracker messages; 3 is the console's own trouble, such as a full disk.
            if ($torrent.error -eq 3) { throw "The PS5 reports: $($torrent.errorString)" }
            if (& $Until -Torrent $torrent @With) { return $torrent }
        } else {
            if (($now - $heard).TotalSeconds -ge $patience) { throw "The PS5 has not answered for $(Format-RomSpan -Seconds $patience)." }
            Update-DlJobProgress -Job $Job -Message 'waiting for the PS5 (is it on?)' -Force
        }
        Wait-DlDelay -Seconds $script:ROM_PS5_POLL_SEC
    }
}

function Update-RomPs5Download {
    # One look at a download in progress; $true when it is complete. -Watch carries the stall clock between looks.
    [CmdletBinding()]
    [OutputType([bool])]
    param($Job, [hashtable]$Link, $Torrent, [hashtable]$Watch)

    if ($Torrent.leftUntilDone -eq 0) { return $true }
    $now = Get-DlUtcNow
    # A console that was away is not a stalled download.
    if ($Link.Missed) { $Watch.Grew = $now; $Link.Missed = $false }
    if ($Torrent.status -eq 0 -and -not $Watch.Started) { $Watch.Started = $true; Restart-RomPs5Torrent -Link $Link }
    $have = [long]$Torrent.haveValid + [long]$Torrent.haveUnchecked
    $stall = [double](Get-DlConfig -Section 'rom').telegramStallTimeoutSec
    if ($have -gt $Watch.Bytes -or $Torrent.status -in 1, 2) {
        $Watch.Bytes = [Math]::Max([long]$Watch.Bytes, $have)
        $Watch.Grew = $now
    } elseif (($now - $Watch.Grew).TotalSeconds -ge $stall) {
        throw "stalled: no progress for $(Format-RomSpan -Seconds $stall)"
    } elseif (($now - $Watch.Grew).TotalSeconds -ge $script:ROM_PS5_KICK_SEC -and ($now - $Watch.Kicked).TotalSeconds -ge $script:ROM_PS5_KICK_SEC) {
        $Watch.Kicked = $now
        Restart-RomPs5Torrent -Link $Link -Stop
    }
    Update-DlJobProgress -Job $Job -Done $have -Total ([long]$Torrent.sizeWhenDone) -Current ([string]$Torrent.name) -Message $script:ROM_STEP_DOWNLOADING
    return $false
}

function Wait-RomPs5Download {
    [CmdletBinding()]
    param($Job, [hashtable]$Link, [hashtable]$Watch)

    $Watch.Grew = Get-DlUtcNow
    [void](Wait-RomPs5State -Job $Job -Link $Link -Until 'Update-RomPs5Download' -With @{ Job = $Job; Link = $Link; Watch = $Watch })
}

function Test-RomPs5Stopped {
    [CmdletBinding()]
    [OutputType([bool])]
    param($Torrent)

    return ($Torrent.status -eq 0)
}

function Test-RomPs5Verified {
    # The verify may start late or be over before the first look, so not seeing it for a while counts as done.
    [CmdletBinding()]
    [OutputType([bool])]
    param($Torrent, [hashtable]$Seen)

    if ($Torrent.status -in 1, 2) { $Seen.Verifying = $true; return $false }
    return ($Seen.Verifying -or ((Get-DlUtcNow) - $Seen.Since).TotalSeconds -ge $script:ROM_PS5_VERIFY_SEEN_SEC)
}

function Test-RomPs5Download {
    # Stops the torrent, verifies it, and says whether it is really complete.
    [CmdletBinding()]
    [OutputType([bool])]
    param($Job, [hashtable]$Link)

    Set-RomStep -Job $Job -Step $script:ROM_STEP_VERIFYING
    Stop-TransmissionTorrent -BaseUrl $Link.Url -Hash $Link.Hash
    # Verifying right after a stop would start it again.
    [void](Wait-RomPs5State -Job $Job -Link $Link -Until 'Test-RomPs5Stopped')
    Test-TransmissionTorrent -BaseUrl $Link.Url -Hash $Link.Hash
    $seen = @{ Verifying = $false; Since = Get-DlUtcNow }
    $torrent = Wait-RomPs5State -Job $Job -Link $Link -Until 'Test-RomPs5Verified' -With @{ Seen = $seen }
    return ($torrent.leftUntilDone -eq 0)
}

function Receive-RomPs5Download {
    # Waits for the download and verifies it; 100% can be false after a network drop.
    [CmdletBinding()]
    param($Job, [hashtable]$Link)

    $watch = @{ Bytes = [long]-1; Started = $false; Kicked = [datetime]::MinValue }
    for ($round = 1; $round -le $script:ROM_PS5_VERIFY_ROUNDS; $round++) {
        Set-RomStep -Job $Job -Step $script:ROM_STEP_DOWNLOADING
        Wait-RomPs5Download -Job $Job -Link $Link -Watch $watch
        if (Test-RomPs5Download -Job $Job -Link $Link) {
            $Job.state.verified = $true
            Save-DlJob -Job $Job
            return
        }
        Write-DlLog -Level WARN -Message 'The verify found missing data; downloading it again.'
        $watch.Bytes = [long]-1
        Restart-RomPs5Torrent -Link $Link
    }
    throw "The download failed verification $($script:ROM_PS5_VERIFY_ROUNDS) times."
}

function Install-RomPs5Item {
    # All pending .pkg files in one call, which orders game, update and DLC.
    [CmdletBinding()]
    param($Job, [hashtable]$Link)

    $pending = @($Job.state.items | Where-Object { $_.action -eq 'install' -and $_.status -ne 'done' })
    if ($pending.Count -eq 0) { return }
    Set-RomStep -Job $Job -Step $script:ROM_STEP_INSTALLING
    Connect-RomPs5 -Link $Link
    $paths = @($pending | ForEach-Object { "$($script:ROM_PS5_DOWNLOAD_DIR)/$($_.source)" })
    $results = @(Install-DlPs5Pkg -Address $Link.Address -Path $paths -Name $Job.title)
    $titles = foreach ($group in ($results | Group-Object -Property TitleId)) {
        $old = @($group.Group | Where-Object { -not $_.AlreadyInstalled }).Count -eq 0
        "$($group.Name)$(if ($old) { ' (already installed)' })"
    }
    $Job.state.installed = @($Job.state.installed) + @($titles)
    foreach ($item in $pending) { $item.status = 'done' }
    Save-DlJob -Job $Job
}

function Move-RomPs5Item {
    # Puts each remaining file or folder in its place; nothing already there is overwritten.
    [CmdletBinding()]
    param($Job, [hashtable]$Link)

    foreach ($item in @($Job.state.items | Where-Object { $_.action -ne 'install' -and $_.status -ne 'done' })) {
        Set-RomStep -Job $Job -Step $script:ROM_STEP_FILING
        Connect-RomPs5 -Link $Link
        $source = "$($script:ROM_PS5_DOWNLOAD_DIR)/$($item.source)"
        $target = [string]$item.target
        if ((Get-DlPs5ItemType -Address $Link.Address -Path $target) -ne 'Missing') {
            # Ours after all when the job was stopped halfway: the source has moved, or the console finished the
            # unpack without us (the target gets its name only once it is complete).
            if ($item.status -ne 'started' -and (Get-DlPs5ItemType -Address $Link.Address -Path $source) -ne 'Missing') { throw "Already on the PS5: $target" }
        } else {
            New-DlPs5Directory -Address $Link.Address -Path $target.Substring(0, $target.LastIndexOf('/'))
            if ($item.action -eq 'unpack') {
                $item.status = 'started'
                Save-DlJob -Job $Job
                Expand-DlPs5Nsz -Address $Link.Address -Path $source -Destination $target
            } else { Move-DlPs5Item -Address $Link.Address -Path $source -Destination $target }
        }
        $item.status = 'done'
        $Job.state.installed = @($Job.state.installed) + $target
        Save-DlJob -Job $Job
    }
}

function Remove-RomPs5Download {
    # Deletes the torrent and its data; returns a note when a folder of it is left behind.
    [CmdletBinding()]
    [OutputType([string])]
    param($Job, [hashtable]$Link)

    Set-RomStep -Job $Job -Step $script:ROM_STEP_CLEANING_UP
    Connect-RomPs5 -Link $Link
    Stop-TransmissionTorrent -BaseUrl $Link.Url -Hash $Link.Hash
    Remove-TransmissionTorrent -BaseUrl $Link.Url -Hash $Link.Hash
    $deadline = (Get-DlUtcNow).AddSeconds($script:ROM_PS5_REMOVE_WAIT_SEC)
    while ($true) {
        $read = Read-RomPs5Torrent -Link $Link
        if ($read.Answered -and -not $read.Torrent) { break }
        if ((Get-DlUtcNow) -ge $deadline) { throw 'Transmission still lists it.' }
        Wait-DlDelay -Seconds $script:ROM_PS5_POLL_SEC
    }
    $folder = "$($script:ROM_PS5_DOWNLOAD_DIR)/$($Job.state.torrentName)"
    if ((Get-DlPs5ItemType -Address $Link.Address -Path $folder) -eq 'Missing') { return '' }
    return "Left on the PS5, delete it by hand: $folder"
}

function Invoke-RomPs5Job {
    <#
    .SYNOPSIS
    The worker of a PS5 job; returns @{ Status; Message }. dl resume carries on where it stopped.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $state = $Job.state
    try {
        Import-DlPs5Tools
        $link = New-RomPs5Link -Hash ([string]$state.ps5Hash)
        if (@($state.items | Where-Object { $_.status -ne 'done' }).Count -gt 0) {
            if (-not $state.verified) { Receive-RomPs5Download -Job $Job -Link $link }
            Install-RomPs5Item -Job $Job -Link $link
            Move-RomPs5Item -Job $Job -Link $link
        }
        if ($state.ps5Hash) {
            try {
                $state.manualNote = Remove-RomPs5Download -Job $Job -Link $link
            } catch {
                throw "Installed, but the download could not be deleted from the PS5: $($_.Exception.Message) dl resume $($Job.id) tries again."
            }
            $state.ps5Hash = ''
        }
        Set-RomStep -Job $Job -Step $script:ROM_STEP_DONE
        $after = if ($state.manualNote) { [string]$state.manualNote } else { 'The download was deleted from the console.' }
        return @{ Status = 'completed'; Message = "On the PS5: $(@($state.installed) -join ', '). $after" }
    } catch {
        Write-DlLog -Level ERROR -Message $_.Exception.Message
        return @{ Status = 'failed'; Message = $_.Exception.Message }
    }
}
