# A rom job's state: the steps it reports, the fields every job starts with, and the callbacks that report on it.

$script:ROM_STEP_DOWNLOADING = 'downloading'
$script:ROM_STEP_EXTRACTING = 'extracting'
$script:ROM_STEP_FILING = 'filing'
$script:ROM_STEP_STEAM_SYNC = 'steam-sync'
$script:ROM_STEP_DONE = 'done'
# Every step a job reports in state.step, in the order a download goes through them.
$script:ROM_STEPS = @($script:ROM_STEP_DOWNLOADING, $script:ROM_STEP_EXTRACTING, $script:ROM_STEP_FILING, $script:ROM_STEP_STEAM_SYNC, $script:ROM_STEP_DONE)
# Stopping a job in these leaves half a game in the library, or Steam closed.
$script:ROM_UNSTOPPABLE_STEPS = @($script:ROM_STEP_FILING, $script:ROM_STEP_STEAM_SYNC)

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
