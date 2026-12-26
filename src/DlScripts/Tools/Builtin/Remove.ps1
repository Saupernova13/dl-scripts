# dl remove <id or name>: stop a download and delete what it left unfinished. Finished files stay; only a torrent
# removed by id with --files loses them too.

function Remove-DlJobDownload {
    # Removes one job and returns the result.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    Remove-DlJob -Id $Job.id
    $kept = "Finished files stay in $($Job.destination)."
    $message = if ($Job.status -eq 'completed') { "The job record is gone. $kept" } else { "Stopped it and deleted its unfinished files. $kept" }
    return (New-DlResult -Tool 'remove' -Status removed -Title $Job.title -Message $message -Data @{ jobId = $Job.id; destination = $Job.destination })
}

function Invoke-DlRemove {
    <#
    .SYNOPSIS
    Removes a download: a background job or a torrent in qBittorrent. Its unfinished files are deleted, finished files stay.
    .DESCRIPTION
    Name a job or torrent by its id (dl jobs shows job ids; a torrent's id is the first 12 characters of its
    hash) or by some words of its name. When several match, nothing is changed and they are listed with their ids.
    --files also deletes a torrent's finished files, permanently, so it only works with an id and only for a
    torrent: the finished files of a job always stay.
    .PARAMETER Query
    The id, or words of the name.
    .PARAMETER Files
    Also delete the finished files of a torrent (by id only).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query,
        [switch]$Files
    )

    $pick = Select-DlDownload -Tool 'remove' -Action remove -Query $Query -NeedsId:$Files
    if ($pick.Result) {
        return $pick.Result
    }
    $download = $pick.Download
    if ($download.kind -eq 'job') {
        if ($Files) {
            throw (New-DlUsageError -Message '--files only works for a torrent: the finished files of a job always stay.')
        }
        return (Remove-DlJobDownload -Job $download.job)
    }
    $message = Remove-DlTorrentDownload -Torrent $download.torrent -DeleteFiles:$Files
    return (New-DlResult -Tool 'remove' -Status removed -Title $download.title -Message $message -Data @{ torrentId = $download.id; destination = [string]$download.torrent.save_path })
}

Register-DlCommand -Name 'remove' -Function 'Invoke-DlRemove' -Summary 'Remove a download and its unfinished files'
