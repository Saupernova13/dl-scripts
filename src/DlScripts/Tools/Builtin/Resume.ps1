# dl resume <id or name>: continue a paused, failed or orphaned download. A job's worker is started detached and
# the command returns at once; a torrent is started in qBittorrent. The sys-mon watchdog calls it for orphaned jobs.

function Resume-DlJobDownload {
    # Resumes one job and returns the result: saved when it is complete, started otherwise.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    if ($Job.status -eq 'completed') {
        return (New-DlResult -Tool 'resume' -Status saved -Title $Job.title -Message $Job.message -Data @{ jobId = $Job.id; paths = @($Job.destination) })
    }
    $message = if (Resume-DlJob -Id $Job.id) { 'Resumed in the background.' } else { 'It is already running.' }
    return (New-DlResult -Tool 'resume' -Status started -Title $Job.title -Message $message -Data @{ jobId = $Job.id; destination = $Job.destination })
}

function Invoke-DlResume {
    <#
    .SYNOPSIS
    Continues a paused, failed or orphaned download: a background job (its worker restarts in the background) or a torrent in qBittorrent.
    .DESCRIPTION
    Name a job or torrent by its id (dl jobs shows job ids; a torrent's id is the first 12 characters of its
    hash) or by some words of its name. When several match, nothing is changed and they are listed with their ids.
    .PARAMETER Query
    The id, or words of the name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query)

    $pick = Select-DlDownload -Tool 'resume' -Action resume -Query $Query
    if ($pick.Result) {
        return $pick.Result
    }
    $download = $pick.Download
    if ($download.kind -eq 'job') {
        return (Resume-DlJobDownload -Job $download.job)
    }
    $save = [string]$download.torrent.save_path
    Start-QBittorrentTorrent -BaseUrl (Get-DlQBittorrentUrl) -Hash ([string]$download.torrent.hash)
    return (New-DlResult -Tool 'resume' -Status queued -Title $download.title -Message 'Started in qBittorrent.' -Data @{ torrentId = $download.id; destination = $save })
}

Register-DlCommand -Name 'resume' -Function 'Invoke-DlResume' -Summary 'Continue a paused or failed download'
