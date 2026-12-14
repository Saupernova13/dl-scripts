# The job store and worker runner (ADR 0005). The file contract is docs/job-store.md, which the
# sys-mon watchdog reads: change them together.
#
# Mutable state: DL_JOB_CACHE holds, per job id, the last progress sample (for the speed average)
# and the time of the last save (to throttle progress writes).

$script:DL_JOB_SCHEMA = 1
$script:DL_JOB_ID_LENGTH = 12
$script:DL_JOB_ID_PATTERN = '^[0-9a-f]{12}$'
$script:DL_JOB_FILE_PATTERN = '^[0-9a-f]{12}\.json$'
$script:DL_JOB_PID_START_SLACK_SEC = 5
$script:DL_JOB_SAVE_INTERVAL_SEC = 1
$script:DL_JOB_SPEED_WINDOW_SEC = 10
$script:DL_JOB_JSON_DEPTH = 10
$script:DL_JOB_LOG_TAIL_LINES = 15
$script:DL_JOB_FIELDS = @(
    'schema', 'id', 'tool', 'title', 'status', 'message', 'pid', 'createdAt', 'startedAt',
    'updatedAt', 'completedAt', 'destination', 'progress', 'state'
)
$script:DL_JOB_TIMESTAMP_FIELDS = @('createdAt', 'startedAt', 'updatedAt', 'completedAt')
$script:DL_JOB_ACTIVE_STATUSES = @('pending', 'running')
$script:DL_JOB_FINISHED_STATUSES = @('completed', 'failed')
$script:DL_JOB_REPO_ROOT = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
$script:DL_JOB_CACHE = @{ Samples = @{} }

Register-DlConfigDefaults -Section 'jobs' -Values @{ keepDays = 7 }

function Get-DlJobDirectory {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return Initialize-DlDirectory -Path (Join-Path (Get-DlDataRoot) 'jobs')
}

function Get-DlJobPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Id)

    return Join-Path (Get-DlJobDirectory) "$Id.json"
}

function Get-DlJobLogPath {
    <#
    .SYNOPSIS
    The path of a job's log file, beside its json.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Id)

    return Join-Path (Get-DlJobDirectory) "$Id.log"
}

function Format-DlTimestamp {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][datetime]$Date)

    return $Date.ToUniversalTime().ToString('o')
}

function ConvertTo-DlUtcDate {
    # PowerShell 7 turns ISO strings in JSON into dates and 5.1 does not: accept either.
    [CmdletBinding()]
    [OutputType([datetime])]
    param([Parameter(Mandatory)]$Value)

    if ($Value -is [datetime]) {
        return $Value.ToUniversalTime()
    }
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    return [datetime]::Parse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, $styles)
}

function Read-DlJobFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $job = Read-DlTextFile -Path $Path | ConvertFrom-Json
    foreach ($field in $script:DL_JOB_TIMESTAMP_FIELDS) {
        if ($null -ne $job.$field) {
            $job.$field = Format-DlTimestamp -Date (ConvertTo-DlUtcDate -Value $job.$field)
        }
    }
    return $job
}

function Get-DlJobRecord {
    # The job exactly as stored: what a worker loads and saves back.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    if ($Id -notmatch $script:DL_JOB_ID_PATTERN -or -not (Test-Path -LiteralPath (Get-DlJobPath -Id $Id) -PathType Leaf)) {
        throw (New-Object System.IO.FileNotFoundException -ArgumentList "Job '$Id' not found.")
    }
    return (Read-DlJobFile -Path (Get-DlJobPath -Id $Id))
}

function Save-DlJob {
    <#
    .SYNOPSIS
    Writes a job atomically: a temp file, then a replace, so a reader never sees half a file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $Job.updatedAt = Format-DlTimestamp -Date (Get-DlUtcNow)
    $json = $Job | Select-Object -Property $script:DL_JOB_FIELDS | ConvertTo-Json -Depth $script:DL_JOB_JSON_DEPTH
    $path = Get-DlJobPath -Id $Job.id
    $temp = "$path.tmp"
    Write-DlTextFile -Path $temp -Content $json
    if (Test-Path -LiteralPath $path) {
        [System.IO.File]::Replace($temp, $path, [NullString]::Value)
    } else {
        [System.IO.File]::Move($temp, $path)
    }
}

function New-DlJob {
    <#
    .SYNOPSIS
    Creates and saves a pending job, first deleting finished jobs older than jobs.keepDays.
    .DESCRIPTION
    -Total is the bytes or items expected (0 when unknown). -State is the tool's own resume data.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][ValidateSet('bytes', 'items')][string]$Unit,
        [long]$Total = 0,
        [hashtable]$State = @{}
    )

    Remove-DlExpiredJob -KeepDays ([int](Get-DlConfig -Section 'jobs').keepDays)
    $now = Format-DlTimestamp -Date (Get-DlUtcNow)
    $job = [pscustomobject][ordered]@{
        schema      = $script:DL_JOB_SCHEMA
        id          = [guid]::NewGuid().ToString('N').Substring(0, $script:DL_JOB_ID_LENGTH)
        tool        = $Tool
        title       = $Title
        status      = 'pending'
        message     = ''
        pid         = 0
        createdAt   = $now
        startedAt   = $null
        updatedAt   = $now
        completedAt = $null
        destination = $Destination
        progress    = [pscustomobject][ordered]@{ unit = $Unit; done = [long]0; total = $Total; speedBps = [long]0; etaSec = $null; current = '' }
        state       = $State
    }
    Save-DlJob -Job $job
    return $job
}

function Get-DlProcessStartTime {
    # The UTC start time of a process, $null when it is gone, MinValue when it cannot be read.
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$ProcessId)

    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $process) {
        return $null
    }
    try {
        return $process.StartTime.ToUniversalTime()
    } catch {
        Write-DlLog -Level DEBUG -Message "Start time of process $ProcessId is not readable ($($_.Exception.Message)); treating it as alive."
        return [datetime]::MinValue
    }
}

function Get-DlJobEffectiveStatus {
    # 'orphaned' when a pending or running job's worker is dead, or its pid now belongs to a
    # process that started after the worker did. Derived on read, never stored.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Job)

    if ($script:DL_JOB_ACTIVE_STATUSES -notcontains $Job.status -or $Job.pid -le 0) {
        return [string]$Job.status
    }
    $started = Get-DlProcessStartTime -ProcessId ([int]$Job.pid)
    if ($null -eq $started) {
        return 'orphaned'
    }
    if ($null -ne $Job.startedAt) {
        $claimed = ConvertTo-DlUtcDate -Value $Job.startedAt
        if ($started -gt $claimed.AddSeconds($script:DL_JOB_PID_START_SLACK_SEC)) {
            return 'orphaned'
        }
    }
    return [string]$Job.status
}

function Get-DlJob {
    <#
    .SYNOPSIS
    Reads a job and adds effectiveStatus ('orphaned' when its worker died). Throws FileNotFoundException for an unknown id.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    $job = Get-DlJobRecord -Id $Id
    return (Add-Member -InputObject $job -NotePropertyName effectiveStatus -NotePropertyValue (Get-DlJobEffectiveStatus -Job $job) -PassThru)
}

function Get-DlJobFile {
    [CmdletBinding()]
    param()

    $files = Get-ChildItem -LiteralPath (Get-DlJobDirectory) -Filter '*.json' -File
    return @($files | Where-Object { $_.Name -match $script:DL_JOB_FILE_PATTERN })
}

function Get-DlJobList {
    <#
    .SYNOPSIS
    Returns every job, newest first, each with effectiveStatus.
    #>
    [CmdletBinding()]
    param()

    $jobs = foreach ($file in Get-DlJobFile) {
        try {
            Get-DlJob -Id $file.BaseName
        } catch {
            Write-DlLog -Level WARN -Message "Job file '$($file.Name)' is unreadable and skipped: $($_.Exception.Message)"
        }
    }
    return @($jobs | Sort-Object -Property createdAt -Descending)
}

function Get-DlJobLogTail {
    <#
    .SYNOPSIS
    Returns the last lines of a job's log, or nothing when it has none.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Id,
        [int]$Count = $script:DL_JOB_LOG_TAIL_LINES
    )

    $path = Get-DlJobLogPath -Id $Id
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return @()
    }
    $lines = @((Read-DlTextFile -Path $path) -split "`r?`n" | Where-Object { $_ -ne '' })
    return @($lines | Select-Object -Last $Count)
}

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
            $instant = [Math]::Max(0, ($Done - $sample.Done) / $elapsed)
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
        $progress.etaSec = [int][Math]::Ceiling([Math]::Max(0, $progress.total - $progress.done) / $progress.speedBps)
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

function Remove-DlJobFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    foreach ($path in @((Get-DlJobPath -Id $Id), (Get-DlJobLogPath -Id $Id))) {
        try {
            Remove-Item -LiteralPath $path -Force -ErrorAction Stop
        } catch [System.Management.Automation.ItemNotFoundException] {
            Write-DlLog -Level DEBUG -Message "Nothing to delete at '$path'."
        } catch [System.IO.IOException] {
            Write-DlLog -Level DEBUG -Message "Could not delete '$path': $($_.Exception.Message)"
        }
    }
}

function Remove-DlExpiredJob {
    <#
    .SYNOPSIS
    Deletes completed and failed jobs older than -KeepDays, with their logs.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$KeepDays)

    $cutoff = (Get-DlUtcNow).AddDays(-$KeepDays)
    foreach ($file in Get-DlJobFile) {
        try {
            $job = Read-DlJobFile -Path $file.FullName
        } catch {
            Write-DlLog -Level DEBUG -Message "Job file '$($file.Name)' is unreadable and kept: $($_.Exception.Message)"
            continue
        }
        if ($script:DL_JOB_FINISHED_STATUSES -notcontains $job.status) {
            continue
        }
        $finished = if ($job.completedAt) { $job.completedAt } else { $job.updatedAt }
        if ((ConvertTo-DlUtcDate -Value $finished) -lt $cutoff) {
            Remove-DlJobFile -Id $file.BaseName
        }
    }
}
