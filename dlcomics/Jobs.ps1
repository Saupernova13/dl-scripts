# Background job lifecycle for dlcomics's GetComics file downloads: persist a job to
# JSON, spawn a detached worker, and read job state back for --status / --jobs.
#
# Same shape and status vocabulary as dltv/Jobs.ps1 and dlrom/Jobs.ps1. Job files live in
# <data root>/dlcomics/jobs/<id>.json, the worker's console output beside them in <id>.log.
# The sys-mon watchdog reads these files, so every job carries: id, status, title, message,
# pid, createdAt, startedAt, lastUpdate, completedAt, jobFile, logFile (timestamps ISO-8601 UTC).
#
# Needs lib/Platform.ps1 and lib/Detach.ps1 loaded first.

$script:DLCOMICS_JOB_PENDING   = 'pending'
$script:DLCOMICS_JOB_RUNNING   = 'running'
$script:DLCOMICS_JOB_COMPLETED = 'completed'
$script:DLCOMICS_JOB_FAILED    = 'failed'
$script:DLCOMICS_JOB_ORPHANED  = 'orphaned'
# Statuses that mean a worker should still be alive; anything else is terminal.
$script:DLCOMICS_JOB_ACTIVE = @($script:DLCOMICS_JOB_RUNNING, $script:DLCOMICS_JOB_PENDING)

function Get-DlcomicsUtcStamp { return (Get-Date).ToUniversalTime().ToString('o') }

function Format-DlcomicsSize {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    return "$Bytes B"
}

function Get-DlcomicsJobsDir {
    $dir = Join-DlPath (Get-DlDataRoot) 'dlcomics/jobs'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return $dir
}

function Get-DlcomicsJobPath    { param([string]$JobId) return (Join-Path (Get-DlcomicsJobsDir) "$JobId.json") }
function Get-DlcomicsJobLogPath { param([string]$JobId) return (Join-Path (Get-DlcomicsJobsDir) "$JobId.log") }

# Progress is written every few seconds, so a transient sharing violation (a --status
# reader holding the file) must never kill the download: a failed save is a lost tick.
function Save-DlcomicsJob {
    param([PSCustomObject]$Job, [switch]$Strict)
    try {
        $json = $Job | ConvertTo-Json -Depth 8
        [System.IO.File]::WriteAllText($Job.jobFile, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        if ($Strict) { throw }
    }
}

function Read-DlcomicsJobFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try   { return ([System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) }
    catch { return $null }
}

function Read-DlcomicsJob {
    param([string]$JobId)
    return (Read-DlcomicsJobFile (Get-DlcomicsJobPath $JobId))
}


# -Items are @{ Label; DlsUrl; SizeBytes } records from ConvertFrom-GetComicsPost; -Posts are the
# post titles they came from.
function New-DlcomicsJob {
    param(
        [string]$Title,
        [string]$SeriesName,
        [string]$Destination,       # series folder the files land in
        [string[]]$Posts,
        [object[]]$Items
    )
    $id = [guid]::NewGuid().ToString('N').Substring(0, 12)
    $items = @($Items | ForEach-Object {
        [PSCustomObject]@{ label = $_.Label; dlsUrl = $_.DlsUrl; sizeBytes = [long]$_.SizeBytes; fileName = ''; status = 'pending'; error = '' } })
    return [PSCustomObject]@{
        id          = $id
        source      = 'getcomics'
        status      = $script:DLCOMICS_JOB_PENDING
        title       = $Title
        seriesName  = $SeriesName
        destination = $Destination
        posts       = @($Posts)
        items       = $items
        total       = $items.Count
        done        = 0
        failed      = @()
        current     = ''
        totalBytes  = [long](@($items | ForEach-Object { $_.sizeBytes } | Measure-Object -Sum).Sum)
        doneBytes   = 0
        speedBps    = 0
        etaSec      = $null
        currentProgress = 0.0
        message     = ''
        pid         = 0
        createdAt   = (Get-DlcomicsUtcStamp)
        startedAt   = ''
        completedAt = ''
        lastUpdate  = ''
        jobFile     = (Get-DlcomicsJobPath $id)
        logFile     = (Get-DlcomicsJobLogPath $id)
    }
}

# Stamp a progress update onto the job and flush it.
function Update-DlcomicsJob {
    param([PSCustomObject]$Job, [string]$Status, [string]$Current, [string]$Message)
    if ($Status) { $Job.status = $Status }
    if ($PSBoundParameters.ContainsKey('Current')) { $Job.current = $Current }
    if ($PSBoundParameters.ContainsKey('Message')) { $Job.message = $Message }
    $Job.lastUpdate = (Get-DlcomicsUtcStamp)
    Save-DlcomicsJob -Job $Job
}

# Stamp the terminal outcome: 'completed' only when every item is done.
function Complete-DlcomicsJob {
    param([PSCustomObject]$Job, [string]$Message = '')
    $failed = @($Job.failed).Count
    $ok = ($failed -eq 0 -and [int]$Job.done -ge [int]$Job.total)
    $Job.status = if ($ok) { $script:DLCOMICS_JOB_COMPLETED } else { $script:DLCOMICS_JOB_FAILED }
    $Job.current = ''
    $Job.speedBps = 0
    $Job.etaSec = $null
    if (-not $Message) {
        $Message = if ($ok) { "$($Job.done) of $($Job.total) files saved" }
                   else { "$($Job.done) of $($Job.total) files saved; failed: $(@($Job.failed) -join ', ')" }
    }
    $Job.message = $Message
    $Job.completedAt = (Get-DlcomicsUtcStamp)
    $Job.lastUpdate  = $Job.completedAt
    Save-DlcomicsJob -Job $Job
}

# Launch the worker detached and return immediately. The worker owns the job file from the
# moment it starts and records its own $PID.
function Start-DlcomicsJob {
    param([PSCustomObject]$Job, [Parameter(Mandatory)][string]$ScriptPath)
    $Job.status = $script:DLCOMICS_JOB_PENDING
    Save-DlcomicsJob -Job $Job -Strict
    return (Start-DlDetachedScript -ScriptPath $ScriptPath `
                -ScriptArgs @('-JobFile', $Job.jobFile) `
                -LogFile $Job.logFile -UnitName "dlcomics-$($Job.id)")
}

# A worker that dies hard leaves 'running' behind forever. If the pid is gone and nothing
# wrote an outcome, say so rather than lying.
function Resolve-DlcomicsJobStatus {
    param([PSCustomObject]$Job)
    if ($Job.status -notin $script:DLCOMICS_JOB_ACTIVE) { return $Job.status }
    if (-not $Job.pid) { return $Job.status }
    if (Get-Process -Id $Job.pid -ErrorAction SilentlyContinue) { return $Job.status }
    return $script:DLCOMICS_JOB_ORPHANED
}

# Same progress fields as dltv's status record (doneBytes, totalBytes, dlspeed, eta, ...).
function ConvertTo-DlcomicsStatusObject {
    param($Job, [string]$Status)
    if (-not $Status) { $Status = [string]$Job.status }
    $active = ($Status -eq $script:DLCOMICS_JOB_RUNNING -or $Status -eq $script:DLCOMICS_JOB_PENDING)
    $total = [long]$Job.totalBytes
    $done  = [long]$Job.doneBytes
    $filesTotal = [int]$Job.total
    $filesDone  = [int]$Job.done
    $progress = 0.0
    if ($Status -eq $script:DLCOMICS_JOB_COMPLETED) { $progress = 1.0 }
    elseif ($total -gt 0) { $progress = [Math]::Min(1.0, [double]$done / [double]$total) }
    elseif ($filesTotal -gt 0) { $progress = [double]$filesDone / [double]$filesTotal }
    $speed = $(if ($active) { [long]$Job.speedBps } else { 0L })
    $eta = $(if ($active -and $null -ne $Job.etaSec -and [int]$Job.etaSec -gt 0) { [int]$Job.etaSec } else { $null })
    return [PSCustomObject]([ordered]@{
        id            = [string]$Job.id
        status        = $Status
        source        = 'getcomics'
        name          = [string]$Job.title
        progress      = [Math]::Round($progress, 4)
        doneBytes     = $done
        totalBytes    = $total
        doneGB        = [Math]::Round($done / 1GB, 2)
        totalGB       = [Math]::Round($total / 1GB, 2)
        dlspeed       = $speed
        speedMBps     = [Math]::Round($speed / 1MB, 2)
        eta           = $eta
        filesDone     = $filesDone
        filesTotal    = $filesTotal
        current       = [string]$Job.current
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
function Show-DlcomicsJobStatus {
    param([string]$JobId, [switch]$Json)
    $job = Read-DlcomicsJob $JobId
    if (-not $job) {
        if ($Json) {
            [PSCustomObject]@{ error = "Unknown job: $JobId"; id = $JobId } | ConvertTo-Json
        } else {
            Write-Log "Unknown job: $JobId" 'ERROR'
            Write-Log "Jobs live in $(Get-DlcomicsJobsDir)" 'INFO'
        }
        return $false
    }
    $o = ConvertTo-DlcomicsStatusObject -Job $job -Status (Resolve-DlcomicsJobStatus $job)

    if ($Json) {
        $o | ConvertTo-Json -Depth 5
        return $true
    }

    Write-Host ""
    Write-Host "Job $($o.id)" -ForegroundColor Yellow
    Write-Host "  Status:     $($o.status)" -ForegroundColor Cyan
    Write-Host "  Title:      $($o.name)"
    Write-Host ("  Progress:   {0:N1}%  ({1}/{2} files, {3} of {4})" -f ($o.progress * 100), $o.filesDone, $o.filesTotal, (Format-DlcomicsSize $o.doneBytes), (Format-DlcomicsSize $o.totalBytes)) -ForegroundColor Cyan
    if ($o.current -and $o.status -eq $script:DLCOMICS_JOB_RUNNING) { Write-Host "  Current:    $($o.current)" }
    if ($o.dlspeed -gt 0) { Write-Host "  Speed:      $(Format-DlcomicsSize $o.dlspeed)/s" }
    if ($o.eta) { Write-Host "  ETA:        $([TimeSpan]::FromSeconds($o.eta).ToString('hh\:mm\:ss'))" }
    if (@($o.failed).Count -gt 0) { Write-Host "  Failed:     $(@($o.failed) -join ', ')" -ForegroundColor Red }
    Write-Host "  Folder:     $($o.savePath)"
    Write-Host "  Source:     GetComics direct download"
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

function Show-DlcomicsJobList {
    param([switch]$Json)
    $jobs = @()
    Get-ChildItem -LiteralPath (Get-DlcomicsJobsDir) -Filter '*.json' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        ForEach-Object {
            $j = Read-DlcomicsJobFile $_.FullName
            if ($j) { $jobs += (ConvertTo-DlcomicsStatusObject -Job $j -Status (Resolve-DlcomicsJobStatus $j)) }
        }

    if ($Json) {
        # -InputObject keeps a one-job or empty list an array.
        ConvertTo-Json -InputObject @($jobs) -Depth 5
        return
    }

    if ($jobs.Count -eq 0) {
        Write-Log "No dlcomics jobs yet." 'INFO'
        return
    }

    Write-Host ""
    Write-Host ("{0,-14}  {1,-10}  {2,-7}  {3,-6}  {4}" -f 'JOB ID', 'STATUS', 'FILES', 'DONE', 'TITLE') -ForegroundColor Cyan
    Write-Host ("-" * 78) -ForegroundColor DarkGray
    foreach ($j in $jobs) {
        $color = switch ($j.status) {
            $script:DLCOMICS_JOB_COMPLETED { 'Green'  }
            $script:DLCOMICS_JOB_FAILED    { 'Red'    }
            $script:DLCOMICS_JOB_ORPHANED  { 'Red'    }
            $script:DLCOMICS_JOB_RUNNING   { 'Yellow' }
            default                        { 'Gray'   }
        }
        $title = [string]$j.name
        if ($title.Length -gt 34) { $title = $title.Substring(0, 31) + '...' }
        Write-Host ("{0,-14}  {1,-10}  {2,-7}  {3,-6}  {4}" -f $j.id, $j.status,
            "$($j.filesDone)/$($j.filesTotal)", ('{0:N0}%' -f ($j.progress * 100)), $title) -ForegroundColor $color
    }
    Write-Host ""
    Write-Host "Detail: dlcomics --status <jobId>" -ForegroundColor DarkGray
    Write-Host ""
}

# Drop finished jobs (and their logs) older than the retention window. Active jobs are kept.
function Remove-OldDlcomicsJobs {
    param([int]$KeepDays = 7)
    $cutoff = (Get-Date).AddDays(-$KeepDays)
    Get-ChildItem -LiteralPath (Get-DlcomicsJobsDir) -Filter '*.json' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object {
            $j = Read-DlcomicsJobFile $_.FullName
            if ($j -and ((Resolve-DlcomicsJobStatus $j) -in $script:DLCOMICS_JOB_ACTIVE)) { return }
            Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
            $log = [System.IO.Path]::ChangeExtension($_.FullName, '.log')
            Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
        }
}
