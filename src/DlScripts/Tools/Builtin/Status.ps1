# dl status <id>: one job and the tail of its log.

function Invoke-DlStatus {
    <#
    .SYNOPSIS
    Shows one background job and the last lines of its log.
    .PARAMETER Id
    The job id, as printed by the command that started it or by dl jobs.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][string]$Id)

    try {
        $job = Get-DlJob -Id $Id
    } catch [System.IO.FileNotFoundException] {
        return (New-DlResult -Tool 'status' -Status notFound -Title $Id -Message "No job with id '$Id'.")
    }
    $data = @{
        items   = @(ConvertTo-DlJobItem -Job $job)
        logTail = @(Get-DlJobLogTail -Id $job.id)
    }
    return (New-DlResult -Tool 'status' -Status listed -Title $job.title -Message $job.message -Data $data)
}

Register-DlCommand -Name 'status' -Function 'Invoke-DlStatus' -Summary 'Show one background job and its log'
