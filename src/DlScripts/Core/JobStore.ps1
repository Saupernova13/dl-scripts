# The job store (ADR 0005): paths, read, save, create, list, effective status, retention and log
# tail. The file contract is docs/job-store.md, which the sys-mon watchdog reads: change them together.
#
# Mutable state: none; the job files are the state.

$script:DL_JOB_SCHEMA = 1
$script:DL_JOB_ID_LENGTH = 12
$script:DL_JOB_ID_PATTERN = '^[0-9a-f]{12}$'
$script:DL_JOB_FILE_PATTERN = '^[0-9a-f]{12}\.json$'
$script:DL_JOB_PID_START_SLACK_SEC = 5
$script:DL_JOB_SPAWN_GRACE_SEC = 120
$script:DL_JOB_SAVE_ATTEMPTS = 5
$script:DL_JOB_SAVE_RETRY_SEC = 0.1
$script:DL_JOB_JSON_DEPTH = 10
$script:DL_JOB_LOG_TAIL_LINES = 15
$script:DL_JOB_FIELDS = @(
    'schema', 'id', 'tool', 'title', 'status', 'message', 'pid', 'createdAt', 'startedAt',
    'updatedAt', 'completedAt', 'destination', 'progress', 'state'
)
$script:DL_JOB_TIMESTAMP_FIELDS = @('createdAt', 'startedAt', 'updatedAt', 'completedAt')
$script:DL_JOB_ACTIVE_STATUSES = @('pending', 'running')
$script:DL_JOB_FINISHED_STATUSES = @('completed', 'failed')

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

function Publish-DlJobFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Temp,
        [Parameter(Mandatory)][string]$Path
    )

    if (Test-Path -LiteralPath $Path) {
        [System.IO.File]::Replace($Temp, $Path, [NullString]::Value)
    } else {
        [System.IO.File]::Move($Temp, $Path)
    }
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
    for ($attempt = 1; ; $attempt++) {
        try {
            Publish-DlJobFile -Temp $temp -Path $path
            return
        } catch [System.IO.IOException] {
            # A reader (the watchdog, dl status) can hold the file for a moment.
            if ($attempt -ge $script:DL_JOB_SAVE_ATTEMPTS) {
                throw
            }
            Wait-DlDelay -Seconds $script:DL_JOB_SAVE_RETRY_SEC
        }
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

function Get-DlUnclaimedStatus {
    # A job no worker has claimed (pid 0) stays pending for a grace period, then its spawn is
    # presumed lost (the start failed or the PC went down) and it is orphaned. The grace runs from the
    # last save, so a job resumed long after it was created is pending while its worker starts.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Job)

    $age = (Get-DlUtcNow) - (ConvertTo-DlUtcDate -Value $Job.updatedAt)
    if ($age.TotalSeconds -gt $script:DL_JOB_SPAWN_GRACE_SEC) {
        return 'orphaned'
    }
    return [string]$Job.status
}

function Get-DlJobEffectiveStatus {
    # 'orphaned' when a pending or running job's worker is dead, or its pid now belongs to a
    # process that started after the worker did. Derived on read, never stored.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Job)

    if ($script:DL_JOB_ACTIVE_STATUSES -notcontains $Job.status) {
        return [string]$Job.status
    }
    if ($Job.pid -le 0) {
        return (Get-DlUnclaimedStatus -Job $Job)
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

function Remove-DlJobFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    foreach ($path in @((Get-DlJobPath -Id $Id), (Get-DlJobLogPath -Id $Id), "$(Get-DlJobPath -Id $Id).tmp")) {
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
