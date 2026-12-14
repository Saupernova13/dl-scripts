# dl resume <id>: run a job's worker in this process. Job starters and the sys-mon watchdog use it.

function Invoke-DlResume {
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
        return (New-DlResult -Tool 'resume' -Status notFound -Title $Id -Message "No job with id '$Id'.")
    }
    if ($job.status -eq 'completed') {
        return (New-DlResult -Tool 'resume' -Status saved -Title $job.title -Message $job.message -Data @{ jobId = $job.id; paths = @($job.destination) })
    }
    return (New-DlResult -Tool 'resume' -Status failed -Title $job.title -Message $job.message -Data @{ jobId = $job.id; error = $job.message })
}

Register-DlCommand -Name 'resume' -Function 'Invoke-DlResume' -Summary 'Run a background job in this process' -Hidden
