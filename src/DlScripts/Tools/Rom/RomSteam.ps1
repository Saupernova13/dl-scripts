# Adding installed ROMs to Steam, and the deferred queue behind it.
#
# In Game Mode Steam is the session: it cannot be shut down, SRM's CLI warns that adding while Steam runs
# drops categories, and SRM writes files Steam holds open. Downloading has none of those problems, so only
# the Steam-facing half is gated: on a Deck the sync borrows the desktop for about a minute and hands it
# straight back, and when that is not possible the sync is written to the queue and drained later (`dl
# steam-sync`, which the Desktop Mode autostart entry runs).
#
# The queue is a folder of small JSON files, like the job store: the writer and the drain are different
# processes, often hours apart, and a folder has no single file to corrupt when two land at once.

function Get-RomQueueDir {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return (Join-Path (Get-DlDataRoot) 'srm-queue')
}

function Save-RomQueueEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Entry)

    $Entry.updatedAt = (Get-DlUtcNow).ToString('o')
    Write-DlTextFile -Path (Join-Path (Get-RomQueueDir) "$($Entry.id).json") -Content (ConvertTo-Json -InputObject $Entry -Depth 6)
}

function Get-RomQueueEntry {
    # Every pending entry, oldest first; an unreadable file is skipped with a warning, never blocking the rest.
    [CmdletBinding()]
    param()

    $dir = Get-RomQueueDir
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return @() }
    $entries = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File | Sort-Object LastWriteTime)) {
        try {
            $entry = Read-DlTextFile -Path $file.FullName | ConvertFrom-Json
            if (-not $entry.PSObject.Properties['id']) { $entry | Add-Member -NotePropertyName id -NotePropertyValue $file.BaseName }
            $entries += $entry
        } catch {
            Write-DlLog -Level WARN -Message "Skipping unreadable Steam queue entry: $($file.Name)"
        }
    }
    return @($entries)
}

function Add-RomQueueEntry {
    # Queues a Steam sync. SRM works on whole folders, so two ROMs in one console folder fold into one entry.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$RomDest,
        [string]$RomsBase = '',
        [int]$InstalledCount = 1,
        [string]$Title = ''
    )

    $existing = @(Get-RomQueueEntry | Where-Object { $_.romDest -eq $RomDest })
    if ($existing.Count -gt 0) {
        $entry = $existing[0]
        $entry.installedCount = [int]$entry.installedCount + $InstalledCount
        if ($Title -and @($entry.titles) -notcontains $Title) { $entry.titles = @($entry.titles) + $Title }
        Save-RomQueueEntry -Entry $entry
        return [string]$entry.id
    }
    $now = (Get-DlUtcNow).ToString('o')
    $entry = [pscustomobject]@{
        id = [guid]::NewGuid().ToString('N').Substring(0, 12); romDest = $RomDest; romsBase = $RomsBase
        installedCount = $InstalledCount; titles = @($Title | Where-Object { $_ }); queuedBecause = 'gamemode'
        createdAt = $now; updatedAt = $now; attempts = 0; lastError = ''
    }
    Initialize-DlDirectory -Path (Get-RomQueueDir) | Out-Null
    Save-RomQueueEntry -Entry $entry
    return [string]$entry.id
}

function Remove-RomQueueEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    Remove-Item -LiteralPath (Join-Path (Get-RomQueueDir) "$Id.json") -Force -ErrorAction SilentlyContinue
}

function Invoke-RomSrmWrapper {
    # srm-wrapper when installed; $true when it handled the sync.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$RomDest)

    $config = Get-DlConfig -Section 'rom'
    $wrapper = Find-RomSrmWrapper -Configured ([string]$config.srmWrapperCmd)
    if (-not $wrapper) { return $false }
    $arguments = @('--rom-dir', $RomDest, '--restart-steam', ([string]$config.srmRestartSteam))
    if ($config.srmExe) { $arguments += @('--srm', [string]$config.srmExe) }
    try {
        & $wrapper @arguments
        if ($LASTEXITCODE -eq 0) {
            Write-DlLog -Level SUCCESS -Message 'Steam sync handled by srm-wrapper.'
            return $true
        }
        Write-DlLog -Level WARN -Message "srm-wrapper exited with code $LASTEXITCODE; falling back to the built-in SRM logic."
    } catch {
        Write-DlLog -Level WARN -Message "srm-wrapper failed: $($_.Exception.Message); falling back to the built-in SRM logic."
    }
    return $false
}

function Invoke-RomSrmInDesktop {
    # Game Mode: borrow the desktop for one sync and give it back. False means the round trip could not be made
    # and the caller should queue; the Deck is never left on the desktop. The worker survives the switch because
    # it runs under systemd --user, not in the session cgroup.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$RomDest, [string]$RomsBase, [int]$InstalledCount)

    $deckyWasUp = Test-RomDeckyActive
    Write-DlLog -Level INFO -Message 'Game Mode is active - switching to Desktop Mode to run Steam ROM Manager'
    if (-not (Set-RomSteamSession -Session 'plasma')) {
        Write-DlLog -Level WARN -Message 'Could not leave Game Mode (steamos-session-select unavailable or refused).'
        return $false
    }
    if (-not (Wait-RomDesktopSession -TimeoutSec 120)) {
        Write-DlLog -Level WARN -Message 'Desktop session did not become usable within 120s.'
        [void](Set-RomSteamSession -Session 'gamescope')
        Restore-RomDecky -WasActive:$deckyWasUp
        return $false
    }
    try {
        Sync-RomToSteam -RomDest $RomDest -RomsBase $RomsBase -InstalledCount $InstalledCount -AlreadyDeferred
        return $true
    } catch {
        Write-DlLog -Level ERROR -Message "Steam sync failed in the borrowed desktop session: $($_.Exception.Message)"
        return $false
    } finally {
        if (Set-RomSteamSession -Session 'gamescope') { Write-DlLog -Level SUCCESS -Message 'Back in Game Mode.' }
        else { Write-DlLog -Level WARN -Message 'Could not switch back to Game Mode.' }
        Restore-RomDecky -WasActive:$deckyWasUp
    }
}

function Sync-RomToSteam {
    # Adds freshly installed ROM(s) to Steam. -AlreadyDeferred is set by the queue drain, which has established
    # that this is a safe moment to touch Steam; without it the drain would re-queue what it just picked up.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RomDest,
        [string]$RomsBase = '',
        [int]$InstalledCount = 1,
        [string]$Title = '',
        [switch]$AlreadyDeferred
    )

    $config = Get-DlConfig -Section 'rom'
    if (-not $AlreadyDeferred -and (Test-RomGameMode)) {
        if ([bool]$config.srmAutoSwitchSession) {
            if (Invoke-RomSrmInDesktop -RomDest $RomDest -RomsBase $RomsBase -InstalledCount $InstalledCount) { return }
            Write-DlLog -Level WARN -Message 'Falling back to the deferred queue.'
        }
        if ([bool]$config.srmDeferInGameMode) {
            $id = Add-RomQueueEntry -RomDest $RomDest -RomsBase $RomsBase -InstalledCount $InstalledCount -Title $Title
            Write-DlLog -Level INFO -Message "Game Mode detected - Steam sync deferred (queue id $id). It runs in Desktop Mode, or now with: dl steam-sync"
            return
        }
    }
    Write-DlLog -Level INFO -Message "Syncing $InstalledCount new ROM(s) to Steam"
    if (Invoke-RomSrmWrapper -RomDest $RomDest) { return }
    Invoke-RomSrmAdd -RomDest $RomDest -RomsBase $RomsBase
}

function Complete-RomSyncSession {
    # Desktop Mode is only a means to an end: hand the Deck back to Game Mode once the sync landed (the last thing
    # before returning, because the switch tears the desktop session down).
    [CmdletBinding()]
    param([switch]$NoGameMode)

    if ($NoGameMode -or -not [bool](Get-DlConfig -Section 'rom').srmReturnToGameMode -or (Test-RomGameMode)) { return }
    $deckyWasUp = Test-RomDeckyActive
    if (Set-RomSteamSession -Session 'gamescope') { Write-DlLog -Level SUCCESS -Message 'Switched to Game Mode.' }
    Restore-RomDecky -WasActive:$deckyWasUp
}

function Invoke-RomSteamDrain {
    <#
    .SYNOPSIS
    Runs every queued Steam sync (or one full SRM pass when nothing is queued) and returns @{ Drained; Pending; Mode }.
    .DESCRIPTION
    In Game Mode it borrows the desktop (srmAutoSwitchSession) or refuses with Mode 'gamemode', so the queue is
    never emptied by an add that would lose categories.
    #>
    [CmdletBinding()]
    param([switch]$NoGameMode)

    $pending = @(Get-RomQueueEntry)
    $config = Get-DlConfig -Section 'rom'
    $base = [string](Get-RomRoot)
    if (Test-RomGameMode) {
        if ([bool]$config.srmAutoSwitchSession -and (Invoke-RomSrmInDesktop -RomDest $base -RomsBase $base -InstalledCount 0)) {
            foreach ($entry in $pending) { Remove-RomQueueEntry -Id $entry.id }
            return @{ Drained = $pending.Count; Pending = 0; Mode = 'borrowed-desktop' }
        }
        return @{ Drained = 0; Pending = $pending.Count; Mode = 'gamemode' }
    }
    if ($pending.Count -eq 0) {
        # An empty queue still means "add the new ROMs": 'srm add' walks every enabled parser.
        Sync-RomToSteam -RomDest $base -RomsBase $base -InstalledCount 0 -AlreadyDeferred
        Complete-RomSyncSession -NoGameMode:$NoGameMode
        return @{ Drained = 0; Pending = 0; Mode = 'full' }
    }
    $drained = 0
    foreach ($entry in $pending) {
        if (-not (Test-Path -LiteralPath $entry.romDest)) {
            Write-DlLog -Level WARN -Message "Queued folder no longer exists, dropping entry: $($entry.romDest)"
            Remove-RomQueueEntry -Id $entry.id
            continue
        }
        try {
            Sync-RomToSteam -RomDest $entry.romDest -RomsBase $entry.romsBase -InstalledCount ([int]$entry.installedCount) -AlreadyDeferred
            Remove-RomQueueEntry -Id $entry.id
            $drained++
        } catch {
            $entry.attempts = [int]$entry.attempts + 1
            $entry.lastError = $_.Exception.Message
            Save-RomQueueEntry -Entry $entry
            Write-DlLog -Level ERROR -Message "Queued Steam sync failed for $($entry.romDest): $($_.Exception.Message)"
        }
    }
    if ($drained -gt 0) { Complete-RomSyncSession -NoGameMode:$NoGameMode }
    return @{ Drained = $drained; Pending = @(Get-RomQueueEntry).Count; Mode = 'queue' }
}

function Invoke-DlSteamSync {
    <#
    .SYNOPSIS
    Adds queued and new ROMs to Steam through Steam ROM Manager, in Desktop Mode (on a Deck from Game Mode it borrows the desktop).
    .DESCRIPTION
    Drains the queue of syncs that Game Mode postponed; with nothing queued it runs one full Steam ROM Manager
    pass. Afterwards a Deck is handed back to Game Mode unless --no-game-mode is given (the Desktop Mode
    autostart entry passes it, because the user has just arrived on the desktop).
    .PARAMETER NoGameMode
    Stay in Desktop Mode afterwards.
    #>
    [CmdletBinding()]
    param([switch]$NoGameMode)

    $outcome = Invoke-RomSteamDrain -NoGameMode:$NoGameMode
    $data = @{ drained = $outcome.Drained; pending = $outcome.Pending; mode = $outcome.Mode }
    if ($outcome.Mode -eq 'gamemode') {
        return (New-DlResult -Tool 'steam-sync' -Status failed -Title 'Steam sync' -Data $data `
                -Message "Game Mode is active: $($outcome.Pending) queued sync(s) not run. Switch to Desktop Mode, or enable rom.srmAutoSwitchSession.")
    }
    return (New-DlResult -Tool 'steam-sync' -Status saved -Title 'Steam sync' -Data $data -Message "Steam sync done ($($outcome.Mode)): $($outcome.Drained) queued sync(s) run.")
}

Register-DlCommand -Name 'steam-sync' -Function 'Invoke-DlSteamSync' -Summary 'Add queued and new ROMs to Steam (Steam ROM Manager)'
