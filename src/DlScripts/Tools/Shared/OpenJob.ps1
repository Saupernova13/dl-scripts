# An item (episode, chapter, file) belongs to at most one unfinished job: running the same command
# again returns that job instead of starting a second worker on the same files.

function Get-DlOpenJob {
    <#
    .SYNOPSIS
    Returns the unfinished jobs (pending, running, paused or orphaned) of a tool for a destination, newest first.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Destination
    )

    return @(Get-DlJobList | Where-Object { $_.tool -eq $Tool -and $_.destination -eq $Destination -and $_.effectiveStatus -notin @('completed', 'failed') })
}

function Join-DlOpenJob {
    <#
    .SYNOPSIS
    Logs that the work is already in -Job and continues it when it is paused or orphaned (nothing happens to a live job).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    Resume-DlJob -Id $Job.id | Out-Null
    Write-DlLog -Level INFO -Message "$($Job.title) is already downloading in job $($Job.id)"
}

function Split-DlJobItem {
    <#
    .SYNOPSIS
    Splits -Item into those no unfinished job of the tool and destination has (Free) and the first job that has one (Job, else $null).
    .DESCRIPTION
    -Key names the property that identifies an item. Every job that owns a wanted item is joined (continued
    when paused). Done items of a job are free again.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Item,
        [Parameter(Mandatory)][string]$Key
    )

    # Two workers on one item lock each other out of its .part files, so an item belongs to one unfinished job.
    # shortcut: two runs that get here in the same instant both start; lock the job store if that ever happens.
    $owner = @{}
    foreach ($job in @(Get-DlOpenJob -Tool $Tool -Destination $Destination)) {
        if (-not $job.state -or -not $job.state.PSObject.Properties['items']) { continue }
        foreach ($held in @($job.state.items | Where-Object { $_.status -ne 'done' })) {
            $owner[[string]$held.$Key] = $job
        }
    }
    $free = [System.Collections.Generic.List[object]]::new()
    $joined = [ordered]@{}
    foreach ($candidate in $Item) {
        $job = $owner[[string]$candidate.$Key]
        if ($job) { $joined[[string]$job.id] = $job } else { $free.Add($candidate) }
    }
    foreach ($job in $joined.Values) { Join-DlOpenJob -Job $job }
    return [pscustomobject]@{ Free = @($free); Job = $(if ($joined.Count -gt 0) { @($joined.Values)[0] } else { $null }) }
}
