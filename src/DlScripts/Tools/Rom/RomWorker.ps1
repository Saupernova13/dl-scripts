# The rom background worker. A job's state.kind picks the download: web (a list of URLs: The Repo's links, or one
# zip of the Wii archive), torrent (one file of the PS2 archive torrent) or telegram (a bot's torrent). Each returns
# @{ Installed; ManualNote; SteamSync; Reason }; a Reason means failed. The shared tail adds the result to Steam and
# builds the final message.
#
# Resumable: dl resume <id> re-runs a failed or orphaned job; a done link is skipped, a partial download
# continues, and a torrent already in qBittorrent is waited for again, not added twice.

$script:ROM_JOB_RUNNERS = @{
    web = { param($Job) Invoke-RomWebJob -Job $Job }
    torrent = { param($Job) Invoke-RomPs2Job -Job $Job }
    telegram = { param($Job) Invoke-RomTelegramJob -Job $Job }
}

function Get-RomWorkDir {
    # Beside the ROMs: the final move is a rename, and PowerShell 5.1 cannot move a folder across drives.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Job)

    return (Join-Path (Join-Path (Split-Path -Parent $Job.destination) $script:ROM_TORRENT_STAGING) $Job.id)
}

function Join-RomNote {
    # Notes from several sources as one line.
    [CmdletBinding()]
    [OutputType([string])]
    param([string[]]$Note)

    return (@($Note | Where-Object { $_ }) -join '; ')
}

function Invoke-RomWebJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $state = $Job.state
    $work = Initialize-DlDirectory -Path (Get-RomWorkDir -Job $Job)
    $onStep = New-RomStepReporter -Job $Job
    $failed = @()
    $installed = @()
    $notes = @()
    $steam = $false
    $offset = [long]0
    foreach ($item in @($state.items)) {
        if ($item.status -eq 'done') { $installed += @($item.path); $steam = $true; continue }
        $name = ([string]$item.label) -replace '[<>:"/\\|?*]', '_'
        $path = Join-Path $work $name
        Set-RomStep -Job $Job -Step $script:ROM_STEP_DOWNLOADING -Current ([string]$item.label)
        try {
            [void](Save-DlHttpFile -Uri $item.url -Path $path -OnProgress (New-RomProgressReporter -Job $Job -Offset $offset))
            $offset += Get-DlFileLength -Path $path
            $result = Invoke-RomInstall -ContentPath $path -RomDest $Job.destination -Title ([System.IO.Path]::GetFileNameWithoutExtension($path)) `
                -Folder ([string]$state.platform) -WorkDir $work -NoExtract:([bool]$state.noExtract) -OnStep $onStep
            if ($result.Reason) { throw "$($result.Reason) The download is kept: $path" }
            $item.status = 'done'
            $item.path = @($result.Installed)
            $installed += @($result.Installed)
            $steam = $steam -or [bool]$result.SteamSync
            $notes += [string]$result.ManualNote
        } catch {
            $item.status = 'failed'
            $failed += "$($item.label) ($($_.Exception.Message))"
            Write-DlLog -Level ERROR -Message "$($item.label) failed: $($_.Exception.Message)"
        }
        Save-DlJob -Job $Job
    }
    $reason = if ($failed.Count -gt 0) { "$($failed.Count) of $(@($state.items).Count) download(s) failed: $($failed -join ', ')" } else { $null }
    $vita = if ($state.build -eq $script:VITA_BUILD_EMU) { 'Vita3K build, left zipped on purpose: install it from Vita3K itself.' } else { '' }
    $left = if ($failed.Count -eq 0) { Remove-RomLeftover -Path $work } else { '' }
    $note = Join-RomNote -Note (@(if ($vita) { $vita } else { $notes }) + $left)
    return @{ Installed = $installed; ManualNote = $note; SteamSync = $steam; Reason = $reason }
}

function Add-RomSteamStep {
    # Adds what was installed to Steam. A Steam failure never fails the job: the ROM is in place.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)]$Outcome)

    if ($Job.state.noSteam -or -not [bool](Get-DlConfig -Section 'rom').steamSync -or -not $Outcome.SteamSync -or @($Outcome.Installed).Count -eq 0) { return }
    Set-RomStep -Job $Job -Step $script:ROM_STEP_STEAM_SYNC
    try {
        Sync-RomToSteam -RomDest $Job.destination -RomsBase (Split-Path -Parent $Job.destination) -InstalledCount @($Outcome.Installed).Count -Title $Job.title
    } catch {
        Write-DlLog -Level WARN -Message "Steam sync failed: $($_.Exception.Message). The ROM is in place."
    }
}

function Invoke-DlRomJob {
    <#
    .SYNOPSIS
    The rom worker: downloads and installs what the job describes, adds it to Steam and reports the outcome.
    .DESCRIPTION
    Returns @{ Status = 'completed' } when the ROM is installed, else failed with the reason ("stalled:" when
    a torrent stopped making progress; dl resume <id> waits for it again).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    Write-DlLog -Level INFO -Message "Worker started: $($Job.title) ($($Job.state.kind))"
    # Its destination is on the console, not a folder here.
    if ($Job.state.kind -eq 'ps5') { return (Invoke-RomPs5Job -Job $Job) }
    Initialize-DlDirectory -Path $Job.destination | Out-Null
    Set-RomStep -Job $Job -Step $script:ROM_STEP_DOWNLOADING
    $runner = $script:ROM_JOB_RUNNERS[[string]$Job.state.kind]
    $outcome = if ($runner) { & $runner $Job } else { @{ Installed = @(); ManualNote = ''; SteamSync = $false; Reason = "Unknown job kind '$($Job.state.kind)'." } }
    if ($outcome.Reason) { return @{ Status = 'failed'; Message = [string]$outcome.Reason } }
    $installed = @($outcome.Installed)
    $Job.state.installed = $installed
    if ($outcome.ManualNote) { $Job.state.manualNote = [string]$outcome.ManualNote }
    if ($Job.state.platform -eq 'ps2' -and $installed.Count -gt 0) {
        $Job.state.handoff = Get-Ps2Handoff -Title $Job.title -Region ([string]$Job.state.region)
    }
    Add-RomSteamStep -Job $Job -Outcome $outcome
    Set-RomStep -Job $Job -Step $script:ROM_STEP_DONE
    Save-DlJob -Job $Job
    $message = "Installed: $($installed -join ', ')"
    if ($outcome.ManualNote) { $message = "Installed - manual step: $($outcome.ManualNote) ($($installed -join ', '))" }
    return @{ Status = 'completed'; Message = $message }
}
