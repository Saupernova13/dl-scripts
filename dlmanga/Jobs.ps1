# Background job lifecycle for dlmanga's Weeb Central chapter downloads: persist a job to
# JSON, spawn a detached worker, and read job state back for --status / --jobs.
#
# Same shape and status vocabulary as dltv/Jobs.ps1 and dlrom/Jobs.ps1. Job files live in
# <data root>/dlmanga/jobs/<id>.json, the worker's console output beside them in <id>.log.
# The sys-mon watchdog reads these files, so every job carries: id, status, title, message,
# pid, createdAt, startedAt, lastUpdate, completedAt, jobFile, logFile (timestamps ISO-8601 UTC).
#
# Needs lib/Platform.ps1 and lib/Detach.ps1 loaded first.

$script:DLMANGA_JOB_PENDING   = 'pending'
$script:DLMANGA_JOB_RUNNING   = 'running'
$script:DLMANGA_JOB_COMPLETED = 'completed'
$script:DLMANGA_JOB_FAILED    = 'failed'
$script:DLMANGA_JOB_ORPHANED  = 'orphaned'
# Statuses that mean a worker should still be alive; anything else is terminal.
$script:DLMANGA_JOB_ACTIVE = @($script:DLMANGA_JOB_RUNNING, $script:DLMANGA_JOB_PENDING)

function Get-DlmangaUtcStamp { return (Get-Date).ToUniversalTime().ToString('o') }

function Format-DlmangaSize {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    return "$Bytes B"
}

function Get-DlmangaJobsDir {
    $dir = Join-DlPath (Get-DlDataRoot) 'dlmanga/jobs'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return $dir
}

function Get-DlmangaJobPath    { param([string]$JobId) return (Join-Path (Get-DlmangaJobsDir) "$JobId.json") }
function Get-DlmangaJobLogPath { param([string]$JobId) return (Join-Path (Get-DlmangaJobsDir) "$JobId.log") }

# Progress is written after every chapter, so a transient sharing violation (a --status
# reader holding the file) must never kill the download: a failed save is a lost tick.
function Save-DlmangaJob {
    param([PSCustomObject]$Job, [switch]$Strict)
    try {
        $json = $Job | ConvertTo-Json -Depth 8
        [System.IO.File]::WriteAllText($Job.jobFile, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        if ($Strict) { throw }
    }
}

function Read-DlmangaJobFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try   { return ([System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) }
    catch { return $null }
}

function Read-DlmangaJob {
    param([string]$JobId)
    return (Read-DlmangaJobFile (Get-DlmangaJobPath $JobId))
}

# -Series is the Weeb Central series record (for ComicInfo.xml); -Chapters are the
# ConvertFrom-WeebCentralChapterList entries still to download.
function New-DlmangaJob {
    param(
        [string]$Title,
        [string]$SeriesName,        # folder-safe name used in file names
        [string]$Shelf,             # Manga | Manhwa | Webtoons
        [string]$Destination,       # series folder the .cbz files land in
        $Series,
        [object[]]$Chapters,
        [int]$DelayMs = 500
    )
    $id = [guid]::NewGuid().ToString('N').Substring(0, 12)
    return [PSCustomObject]@{
        id          = $id
        source      = 'weebcentral'
        status      = $script:DLMANGA_JOB_PENDING
        title       = $Title
        seriesName  = $SeriesName
        shelf       = $Shelf
        destination = $Destination
        series      = $Series
        delayMs     = $DelayMs
        chapters    = @($Chapters | ForEach-Object {
            [PSCustomObject]@{ id = $_.Id; label = $_.Label; number = $_.NumberText; special = [bool]$_.IsSpecial } })
        total       = @($Chapters).Count
        done        = 0
        saved       = 0
        failed      = @()
        current     = ''
        doneBytes   = 0
        message     = ''
        pid         = 0
        createdAt   = (Get-DlmangaUtcStamp)
        startedAt   = ''
        completedAt = ''
        lastUpdate  = ''
        jobFile     = (Get-DlmangaJobPath $id)
        logFile     = (Get-DlmangaJobLogPath $id)
    }
}

# Stamp a progress update onto the job and flush it.
function Update-DlmangaJob {
    param([PSCustomObject]$Job, [string]$Status, [string]$Current, [string]$Message)
    if ($Status) { $Job.status = $Status }
    if ($PSBoundParameters.ContainsKey('Current')) { $Job.current = $Current }
    if ($PSBoundParameters.ContainsKey('Message')) { $Job.message = $Message }
    $Job.lastUpdate = (Get-DlmangaUtcStamp)
    Save-DlmangaJob -Job $Job
}

# Stamp the terminal outcome. 'failed' only when no chapter is on disk (done counts chapters
# saved now or found already present) and some failed.
function Complete-DlmangaJob {
    param([PSCustomObject]$Job, [string]$Message = '')
    $bad = ($Job.done -eq 0 -and @($Job.failed).Count -gt 0)
    $Job.status = if ($bad) { $script:DLMANGA_JOB_FAILED } else { $script:DLMANGA_JOB_COMPLETED }
    $Job.current = ''
    if ($Message) { $Job.message = $Message }
    $Job.completedAt = (Get-DlmangaUtcStamp)
    $Job.lastUpdate  = $Job.completedAt
    Save-DlmangaJob -Job $Job
}

# Launch the worker detached and return immediately. The worker owns the job file from the
# moment it starts and records its own $PID.
function Start-DlmangaJob {
    param([PSCustomObject]$Job, [Parameter(Mandatory)][string]$ScriptPath)
    $Job.status = $script:DLMANGA_JOB_PENDING
    Save-DlmangaJob -Job $Job -Strict
    return (Start-DlDetachedScript -ScriptPath $ScriptPath `
                -ScriptArgs @('-JobFile', $Job.jobFile) `
                -LogFile $Job.logFile -UnitName "dlmanga-$($Job.id)")
}

# A worker that dies hard leaves 'running' behind forever. If the pid is gone and nothing
# wrote an outcome, say so rather than lying.
function Resolve-DlmangaJobStatus {
    param([PSCustomObject]$Job)
    if ($Job.status -notin $script:DLMANGA_JOB_ACTIVE) { return $Job.status }
    if (-not $Job.pid) { return $Job.status }
    if (Get-Process -Id $Job.pid -ErrorAction SilentlyContinue) { return $Job.status }
    return $script:DLMANGA_JOB_ORPHANED
}

function ConvertTo-DlmangaStatusObject {
    param($Job, [string]$Status)
    if (-not $Status) { $Status = [string]$Job.status }
    $total = [int]$Job.total
    $done  = [int]$Job.done
    $progress = 0.0
    if ($Status -eq $script:DLMANGA_JOB_COMPLETED) { $progress = 1.0 }
    elseif ($total -gt 0) { $progress = [Math]::Min(1.0, [double]$done / [double]$total) }
    return [PSCustomObject]([ordered]@{
        id            = [string]$Job.id
        status        = $Status
        source        = 'weebcentral'
        name          = [string]$Job.title
        shelf         = [string]$Job.shelf
        progress      = [Math]::Round($progress, 4)
        chaptersDone  = $done
        chaptersTotal = $total
        current       = [string]$Job.current
        doneBytes     = [long]$Job.doneBytes
        savePath      = [string]$Job.destination
        failed        = @($Job.failed)
        message       = [string]$Job.message
        pid           = $Job.pid
        createdAt     = [string]$Job.createdAt
        startedAt     = [string]$Job.startedAt
        completedAt   = [string]$Job.completedAt
        lastUpdate    = [string]$Job.lastUpdate
    })
}

# -Json prints ONLY the status record, so an agent can parse stdout directly. Returns $false
# for an unknown job.
function Show-DlmangaJobStatus {
    param([string]$JobId, [switch]$Json)
    $job = Read-DlmangaJob $JobId
    if (-not $job) {
        if ($Json) {
            [PSCustomObject]@{ error = "Unknown job: $JobId"; id = $JobId } | ConvertTo-Json
        } else {
            Write-Log "Unknown job: $JobId" 'ERROR'
            Write-Log "Jobs live in $(Get-DlmangaJobsDir)" 'INFO'
        }
        return $false
    }
    $o = ConvertTo-DlmangaStatusObject -Job $job -Status (Resolve-DlmangaJobStatus $job)

    if ($Json) {
        $o | ConvertTo-Json -Depth 5
        return $true
    }

    Write-Host ""
    Write-Host "Job $($o.id)" -ForegroundColor Yellow
    Write-Host "  Status:     $($o.status)" -ForegroundColor Cyan
    Write-Host "  Title:      $($o.name) [$($o.shelf)]"
    Write-Host ("  Progress:   {0:N1}%  ({1}/{2} chapters, {3})" -f ($o.progress * 100), $o.chaptersDone, $o.chaptersTotal, (Format-DlmangaSize $o.doneBytes)) -ForegroundColor Cyan
    if ($o.current -and $o.status -eq $script:DLMANGA_JOB_RUNNING) { Write-Host "  Current:    $($o.current)" }
    if (@($o.failed).Count -gt 0) { Write-Host "  Failed:     $(@($o.failed) -join ', ')" -ForegroundColor Red }
    Write-Host "  Folder:     $($o.savePath)"
    Write-Host "  Source:     Weeb Central direct download (no seeders)"
    Write-Host "  Created:    $($o.createdAt)"
    if ($o.startedAt)   { Write-Host "  Started:    $($o.startedAt)" }
    if ($o.lastUpdate)  { Write-Host "  Last upd:   $($o.lastUpdate)" }
    if ($o.completedAt) { Write-Host "  Completed:  $($o.completedAt)" }
    if ($o.message)     { Write-Host "  Message:    $($o.message)" }
    Write-Host ""

    if ($job.logFile -and (Test-Path -LiteralPath $job.logFile)) {
        Write-Host "--- tail $($job.logFile) ---" -ForegroundColor DarkGray
        Get-Content -LiteralPath $job.logFile -Tail 15 -ErrorAction SilentlyContinue |
            ForEach-Object { Write-Host $_ -ForegroundColor DarkGray }
    }
    return $true
}

function Show-DlmangaJobList {
    param([switch]$Json)
    $jobs = @()
    Get-ChildItem -LiteralPath (Get-DlmangaJobsDir) -Filter '*.json' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        ForEach-Object {
            $j = Read-DlmangaJobFile $_.FullName
            if ($j) { $jobs += (ConvertTo-DlmangaStatusObject -Job $j -Status (Resolve-DlmangaJobStatus $j)) }
        }

    if ($Json) {
        # -InputObject keeps a one-job or empty list an array.
        ConvertTo-Json -InputObject @($jobs) -Depth 5
        return
    }

    if ($jobs.Count -eq 0) {
        Write-Log "No dlmanga jobs yet." 'INFO'
        return
    }

    Write-Host ""
    Write-Host ("{0,-14}  {1,-10}  {2,-9}  {3,-6}  {4}" -f 'JOB ID', 'STATUS', 'CHAPTERS', 'DONE', 'TITLE') -ForegroundColor Cyan
    Write-Host ("-" * 78) -ForegroundColor DarkGray
    foreach ($j in $jobs) {
        $color = switch ($j.status) {
            $script:DLMANGA_JOB_COMPLETED { 'Green'  }
            $script:DLMANGA_JOB_FAILED    { 'Red'    }
            $script:DLMANGA_JOB_ORPHANED  { 'Red'    }
            $script:DLMANGA_JOB_RUNNING   { 'Yellow' }
            default                       { 'Gray'   }
        }
        $title = [string]$j.name
        if ($title.Length -gt 34) { $title = $title.Substring(0, 31) + '...' }
        Write-Host ("{0,-14}  {1,-10}  {2,-9}  {3,-6}  {4}" -f $j.id, $j.status,
            "$($j.chaptersDone)/$($j.chaptersTotal)", ('{0:N0}%' -f ($j.progress * 100)), $title) -ForegroundColor $color
    }
    Write-Host ""
    Write-Host "Detail: dlmanga --status <jobId>" -ForegroundColor DarkGray
    Write-Host ""
}

# Drop finished jobs (and their logs) older than the retention window. Active jobs are kept.
function Remove-OldDlmangaJobs {
    param([int]$KeepDays = 7)
    $cutoff = (Get-Date).AddDays(-$KeepDays)
    Get-ChildItem -LiteralPath (Get-DlmangaJobsDir) -Filter '*.json' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object {
            $j = Read-DlmangaJobFile $_.FullName
            if ($j -and ((Resolve-DlmangaJobStatus $j) -in $script:DLMANGA_JOB_ACTIVE)) { return }
            Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
            $log = [System.IO.Path]::ChangeExtension($_.FullName, '.log')
            Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
        }
}
