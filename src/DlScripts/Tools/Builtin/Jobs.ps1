# dl jobs: every background job, newest first.

function Format-DlJobProgress {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Job)

    $progress = $Job.progress
    if ($progress.total -le 0) {
        return '-'
    }
    if ($progress.unit -eq 'bytes') {
        return '{0}%' -f [int][Math]::Floor(100 * $progress.done / $progress.total)
    }
    return '{0}/{1}' -f $progress.done, $progress.total
}

function ConvertTo-DlJobItem {
    # A copy of the job plus the one-line label the human summary prints.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $label = '{0}  {1}  {2}  {3}  {4}' -f $Job.id, $Job.tool, $Job.effectiveStatus, (Format-DlJobProgress -Job $Job), $Job.title
    return (Add-Member -InputObject ($Job | Select-Object -Property *) -NotePropertyName label -NotePropertyValue $label -PassThru)
}

function Invoke-DlJobs {
    <#
    .SYNOPSIS
    Lists every background job, newest first.
    .DESCRIPTION
    Each job shows its id, tool, status (orphaned when its worker died), progress and title.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The command is named jobs, and Invoke-Dl<Command> is the convention.')]
    [CmdletBinding()]
    param()

    $items = @(Get-DlJobList | ForEach-Object { ConvertTo-DlJobItem -Job $_ })
    $message = switch ($items.Count) {
        0 { 'No jobs.' }
        1 { '1 job' }
        default { "$($items.Count) jobs" }
    }
    return (New-DlResult -Tool 'jobs' -Status listed -Title 'Jobs' -Message $message -Data @{ items = $items })
}

Register-DlCommand -Name 'jobs' -Function 'Invoke-DlJobs' -Summary 'List every background job, newest first'
