# dl pause <id or name>: stop a download without losing what it has. A job's worker is stopped (every job
# survives a dead worker); a torrent is stopped in qBittorrent.

function Suspend-DlJobDownload {
    # Pauses one job and returns the result: paused, or upToDate when it is not running or finished meanwhile.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $data = @{ jobId = $Job.id; destination = $Job.destination }
    if ($Job.status -eq 'paused') {
        return (New-DlResult -Tool 'pause' -Status paused -Title $Job.title -Message 'Already paused.' -Data $data)
    }
    if (@('completed', 'failed') -contains $Job.status) {
        return (New-DlResult -Tool 'pause' -Status upToDate -Title $Job.title -Message "Not running: the job is $($Job.status)." -Data $data)
    }
    $after = Suspend-DlJob -Id $Job.id
    if (@('completed', 'failed') -contains $after.status) {
        return (New-DlResult -Tool 'pause' -Status upToDate -Title $Job.title -Message "It finished before it could be paused: $($after.status)." -Data $data)
    }
    return (New-DlResult -Tool 'pause' -Status paused -Title $Job.title -Message "Stopped. What it has stays. Continue with: dl resume $($Job.id)" -Data $data)
}

function Invoke-DlPause {
    <#
    .SYNOPSIS
    Pauses a download: a background job or a torrent in qBittorrent. What it has already downloaded is kept.
    .DESCRIPTION
    Name a job or torrent by its id (dl jobs shows job ids; a torrent's id is the first 12 characters of its
    hash) or by some words of its name. When several match, nothing is changed and they are listed with their
    ids. Continue with dl resume.
    .PARAMETER Query
    The id, or words of the name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query)

    $pick = Select-DlDownload -Tool 'pause' -Action pause -Query $Query
    if ($pick.Result) {
        return $pick.Result
    }
    $download = $pick.Download
    if ($download.kind -eq 'job') {
        return (Suspend-DlJobDownload -Job $download.job)
    }
    Stop-QBittorrentTorrent -BaseUrl (Get-DlQBittorrentUrl) -Hash ([string]$download.torrent.hash)
    return (New-DlResult -Tool 'pause' -Status paused -Title $download.title -Message "Stopped in qBittorrent. Continue with: dl resume $($download.id)" -Data @{ torrentId = $download.id; destination = [string]$download.torrent.save_path })
}

Register-DlCommand -Name 'pause' -Function 'Invoke-DlPause' -Summary 'Pause a download (a background job or a torrent)'
