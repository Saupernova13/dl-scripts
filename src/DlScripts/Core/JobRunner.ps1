# The job runner (ADR 0005): progress, speed and ETA, completion, starting a detached worker and
# the worker itself. The files it writes are the job store's (JobStore.ps1, docs/job-store.md).
#
# Mutable state: DL_JOB_CACHE holds, per job id, the last progress sample (for the speed average)
# and the time of the last save (to throttle progress writes).

$script:DL_JOB_SAVE_INTERVAL_SEC = 1
$script:DL_JOB_SPEED_WINDOW_SEC = 10
$script:DL_JOB_REPO_ROOT = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
$script:DL_JOB_CACHE = @{ Samples = @{} }

function Get-DlEmaSpeed {
    # Exponential moving average of throughput over about SPEED_WINDOW seconds; the first sample seeds it.
    [CmdletBinding()]
    [OutputType([double])]
    param(
        [Parameter(Mandatory)][double]$Previous,
        [Parameter(Mandatory)][double]$Instant,
        [Parameter(Mandatory)][double]$Elapsed
    )

    if ($Previous -le 0) {
        return $Instant
    }
    $weight = 1 - [Math]::Exp(-$Elapsed / $script:DL_JOB_SPEED_WINDOW_SEC)
    return ($weight * $Instant + (1 - $weight) * $Previous)
}

function Get-DlJobSample {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    $samples = $script:DL_JOB_CACHE.Samples
    if (-not $samples.ContainsKey($Id)) {
        $samples[$Id] = @{ At = $null; Done = [long]0; LastSave = [datetime]::MinValue }
    }
    return $samples[$Id]
}

function Set-DlJobDone {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][long]$Done,
        [Parameter(Mandatory)][datetime]$Now
    )

    $sample = Get-DlJobSample -Id $Job.id
    $progress = $Job.progress
    if ($progress.unit -eq 'bytes' -and $null -ne $sample.At) {
        $elapsed = ($Now - $sample.At).TotalSeconds
        if ($elapsed -gt 0) {
            # [double]0: with an int first argument PowerShell picks Max(int, int), which throws past 2 GiB.
            $instant = [Math]::Max([double]0, ($Done - $sample.Done) / $elapsed)
            $progress.speedBps = [long](Get-DlEmaSpeed -Previous $progress.speedBps -Instant $instant -Elapsed $elapsed)
        }
    }
    $sample.At = $Now
    $sample.Done = $Done
    $progress.done = $Done
}

function Save-DlJobThrottled {
    # Progress is written every few hundred milliseconds by a worker; a save per second is enough,
    # and a reader holding the file at that instant costs one tick, not the download.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][datetime]$Now,
        [switch]$Force
    )

    $sample = Get-DlJobSample -Id $Job.id
    if (-not $Force -and ($Now - $sample.LastSave).TotalSeconds -lt $script:DL_JOB_SAVE_INTERVAL_SEC) {
        return
    }
    try {
        Save-DlJob -Job $Job
        $sample.LastSave = $Now
    } catch [System.IO.IOException] {
        if ($Force) {
            throw
        }
        Write-DlLog -Level DEBUG -Message "Progress of job $($Job.id) was not saved this tick: $($_.Exception.Message)"
    }
}

function Update-DlJobProgress {
    <#
    .SYNOPSIS
    Updates a running job's progress, speed and ETA, saving at most once a second unless -Force.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [long]$Done,
        [long]$Total,
        [string]$Current,
        [string]$Message,
        [switch]$Force
    )

    $now = Get-DlUtcNow
    $progress = $Job.progress
    if ($PSBoundParameters.ContainsKey('Done')) { Set-DlJobDone -Job $Job -Done $Done -Now $now }
    if ($PSBoundParameters.ContainsKey('Total')) { $progress.total = $Total }
    if ($PSBoundParameters.ContainsKey('Current')) { $progress.current = $Current }
    if ($PSBoundParameters.ContainsKey('Message')) { $Job.message = $Message }
    $progress.etaSec = $null
    if ($progress.total -gt 0 -and $progress.speedBps -gt 0) {
        $progress.etaSec = [int][Math]::Ceiling([Math]::Max([double]0, $progress.total - $progress.done) / $progress.speedBps)
    }
    Save-DlJobThrottled -Job $Job -Now $now -Force:$Force
}

function Complete-DlJob {
    <#
    .SYNOPSIS
    Ends a job as completed or failed, with a final message, and saves it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][ValidateSet('completed', 'failed')][string]$Status,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message
    )

    $now = Format-DlTimestamp -Date (Get-DlUtcNow)
    $Job.status = $Status
    $Job.message = $Message
    $Job.completedAt = $now
    $Job.progress.speedBps = [long]0
    $Job.progress.etaSec = $null
    $Job.progress.current = ''
    Save-DlJob -Job $Job
    $script:DL_JOB_CACHE.Samples.Remove($Job.id)
}

function Start-DlJob {
    <#
    .SYNOPSIS
    Starts a job's worker detached (dl resume <id>) and returns the process id.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)]$Job)

    $arguments = @('-NoProfile')
    if (Test-DlWindows) {
        $arguments += @('-ExecutionPolicy', 'Bypass')
    }
    $arguments += @('-File', (Join-Path $script:DL_JOB_REPO_ROOT 'dl.ps1'), 'resume', $Job.id)
    return (Start-DlDetachedProcess -FilePath (Get-DlPowerShellPath) -ArgumentList $arguments -Name $Job.id)
}

function Invoke-DlJobWorkerFunction {
    # Runs the tool's worker. Always returns @{ Status; Message }: a throw becomes a failed outcome.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    try {
        $command = Get-DlCommand -Name $Job.tool
        if (-not $command.Worker) {
            throw "Command '$($Job.tool)' has no worker to resume job $($Job.id)."
        }
        $outcome = @(& $command.Worker -Job $Job) | Select-Object -Last 1
        if ($outcome -isnot [System.Collections.IDictionary] -or @('completed', 'failed') -notcontains $outcome['Status']) {
            throw "Worker '$($command.Worker)' must return @{ Status = 'completed' or 'failed'; Message = ... }."
        }
        $message = if ($outcome.Contains('Message')) { [string]$outcome['Message'] } else { '' }
        return @{ Status = $outcome['Status']; Message = $message }
    } catch {
        Write-DlLog -Level ERROR -Message $_.Exception.Message
        Write-DlLog -Level DEBUG -Message $_.ScriptStackTrace
        return @{ Status = 'failed'; Message = $_.Exception.Message }
    }
}

function Assert-DlJobNotRunning {
    # A manual resume or a mistaken watchdog resume must never double-run a job with a live worker.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $active = $script:DL_JOB_ACTIVE_STATUSES -contains $Job.status
    if ($active -and $Job.pid -gt 0 -and $Job.pid -ne $PID -and (Get-DlJobEffectiveStatus -Job $Job) -ne 'orphaned') {
        throw "Job $($Job.id) is already running in process $($Job.pid)."
    }
}

function Invoke-DlJobWorker {
    <#
    .SYNOPSIS
    Claims a job, runs its tool's worker and records the outcome. Never leaves the job running.
    .DESCRIPTION
    Sets this process's pid and start time on the job, logs to <id>.log and calls the worker the
    job's tool registered. A completed job is returned untouched.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    $job = Get-DlJobRecord -Id $Id
    if ($job.status -eq 'completed') {
        Write-DlLog -Level INFO -Message "Job $Id is already completed."
        return $job
    }
    Assert-DlJobNotRunning -Job $job
    Set-DlLogOption -FilePath (Get-DlJobLogPath -Id $Id)
    $job.pid = $PID
    $job.startedAt = Format-DlTimestamp -Date (Get-DlUtcNow)
    $job.completedAt = $null
    $job.status = 'running'
    Save-DlJob -Job $job
    $outcome = Invoke-DlJobWorkerFunction -Job $job
    Complete-DlJob -Job $job -Status $outcome.Status -Message $outcome.Message
    return $job
}
