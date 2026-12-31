# A rom job's state: its kinds, the steps it reports, the fields every job starts with, and the callbacks that report on it.

$script:ROM_STEP_DOWNLOADING = 'downloading'
$script:ROM_STEP_VERIFYING = 'verifying'
$script:ROM_STEP_EXTRACTING = 'extracting'
$script:ROM_STEP_INSTALLING = 'installing'
$script:ROM_STEP_FILING = 'filing'
$script:ROM_STEP_STEAM_SYNC = 'steam-sync'
$script:ROM_STEP_CLEANING_UP = 'cleaning up'
$script:ROM_STEP_DONE = 'done'
# Every step a job reports in state.step, in the order a download goes through them.
$script:ROM_STEPS = @($script:ROM_STEP_DOWNLOADING, $script:ROM_STEP_VERIFYING, $script:ROM_STEP_EXTRACTING, $script:ROM_STEP_INSTALLING,
    $script:ROM_STEP_FILING, $script:ROM_STEP_STEAM_SYNC, $script:ROM_STEP_CLEANING_UP, $script:ROM_STEP_DONE)
# Stopping a job in these leaves half a game in the library, or Steam closed.
$script:ROM_UNSTOPPABLE_STEPS = @($script:ROM_STEP_INSTALLING, $script:ROM_STEP_FILING, $script:ROM_STEP_STEAM_SYNC, $script:ROM_STEP_CLEANING_UP)

# One record per state.kind:
#   Run($Job)              @{ Status; Message }
#   Control($Job, $Action) dl pause and dl remove
#   Local                  it files into the library on this computer
$script:ROM_JOB_KINDS = @{
    web = [pscustomobject]@{
        Run = { param($Job) Invoke-RomLibraryJob -Job $Job -Download 'Invoke-RomWebJob' }
        Control = { param($Job, $Action) Invoke-RomLibraryControl -Job $Job -Action $Action }
        Local = $true
    }
    torrent = [pscustomobject]@{
        Run = { param($Job) Invoke-RomLibraryJob -Job $Job -Download 'Invoke-RomPs2Job' }
        Control = { param($Job, $Action) Invoke-RomLibraryControl -Job $Job -Action $Action }
        Local = $true
    }
    telegram = [pscustomobject]@{
        Run = { param($Job) Invoke-RomLibraryJob -Job $Job -Download 'Invoke-RomTelegramJob' }
        Control = { param($Job, $Action) Invoke-RomLibraryControl -Job $Job -Action $Action }
        Local = $true
    }
    ps5 = [pscustomobject]@{
        Run = { param($Job) Invoke-RomPs5Job -Job $Job }
        Control = { param($Job, $Action) Invoke-RomPs5Control -Job $Job -Action $Action }
        Local = $false
    }
}

function Get-RomJobKind {
    # The record of a job's kind, or nothing for a job without one or with an unknown one.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    return $script:ROM_JOB_KINDS[[string](Get-DlJobStateValue -Job $Job -Name 'kind' -Default '')]
}

function Test-RomLocalJob {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Job)

    $kind = Get-RomJobKind -Job $Job
    return (-not $kind -or $kind.Local)
}

function Set-RomStep {
    # Records the step on the job and its message, so dl status shows it.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][string]$Step, [string]$Current)

    if ($script:ROM_STEPS -notcontains $Step) { throw "Unknown rom job step '$Step'." }
    $Job.state.step = $Step
    $extra = @{}
    if ($PSBoundParameters.ContainsKey('Current')) { $extra.Current = $Current }
    Update-DlJobProgress -Job $Job -Message $Step -Force @extra
}

function New-RomJobState {
    # The state every rom job starts with; -Fields adds what its kind needs (and may override a default).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)]$Request, [Parameter(Mandatory)][string]$Platform,
        [string]$Build = '', [hashtable]$Fields = @{})

    $state = @{
        kind = $Kind; query = $Request.Query; platform = $Platform; region = $Request.Region; build = $Build
        noExtract = [bool]$Request.NoExtract; noSteam = [bool]$Request.NoSteam
        installed = @(); manualNote = ''; handoff = ''; step = $script:ROM_STEP_DOWNLOADING
    }
    foreach ($key in $Fields.Keys) { $state[$key] = $Fields[$key] }
    return $state
}

function New-RomStepReporter {
    # Reports installer steps on this job. A closure cannot see the module's private functions, so the command is captured.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $setStep = Get-Command -Name Set-RomStep
    return { param($Step) & $setStep -Job $Job -Step $Step }.GetNewClosure()
}

function New-RomProgressReporter {
    # Reports download progress on this job; -Offset adds the bytes of files already downloaded.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job, [long]$Offset = 0)

    $update = Get-Command -Name Update-DlJobProgress
    return {
        param($Done, $Total, $Name)
        $progress = @{ Job = $Job; Done = $Offset + $Done; Total = $Offset + $Total }
        if ($null -ne $Name) { $progress.Current = [string]$Name }
        & $update @progress
    }.GetNewClosure()
}
