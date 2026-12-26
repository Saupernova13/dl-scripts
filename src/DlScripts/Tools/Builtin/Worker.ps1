# dl worker <id>: run a job's worker in this process. Start-DlJob starts it detached; people never type it.

function Invoke-DlWorker {
    <#
    .SYNOPSIS
    Runs a background job's worker in this process, skipping work that is already finished.
    .PARAMETER Id
    The job id.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][string]$Id)

    try {
        $job = Invoke-DlJobWorker -Id $Id
    } catch [System.IO.FileNotFoundException] {
        return (New-DlResult -Tool 'worker' -Status notFound -Title $Id -Message "No job with id '$Id'.")
    }
    if ($job.status -eq 'completed') {
        return (New-DlResult -Tool 'worker' -Status saved -Title $job.title -Message $job.message -Data @{ jobId = $job.id; paths = @($job.destination) })
    }
    if ($job.status -eq 'paused') {
        return (New-DlResult -Tool 'worker' -Status paused -Title $job.title -Message $job.message -Data @{ jobId = $job.id })
    }
    return (New-DlResult -Tool 'worker' -Status failed -Title $job.title -Message $job.message -Data @{ jobId = $job.id; error = $job.message })
}

Register-DlCommand -Name 'worker' -Function 'Invoke-DlWorker' -Summary 'Run a background job in this process' -Hidden
