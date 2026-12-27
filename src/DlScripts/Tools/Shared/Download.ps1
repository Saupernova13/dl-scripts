# What dl pause, dl resume and dl remove work on: a background job or a torrent in qBittorrent, found by id or
# by words of its name. A torrent that an unfinished rom job added counts as that job, never as a second match.

$script:DL_DOWNLOAD_ID_PATTERN = '^[0-9a-f]{12,40}$'
$script:DL_DOWNLOAD_TORRENT_ID_LENGTH = 12
$script:DL_DOWNLOAD_STOPPED_PATTERN = '^(paused|stopped)'
$script:DL_DOWNLOAD_ACTIVE_JOB = @('pending', 'running')
$script:DL_DOWNLOAD_RESUMABLE_JOB = @('paused', 'failed', 'orphaned')
$script:DL_DOWNLOAD_DELETE_ATTEMPTS = 5

function Get-DlJobStateValue {
    # One field of a job's state, or -Default: a state read back from disk has only the fields its kind wrote.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][string]$Name,
        $Default = $null
    )

    $property = if ($null -ne $Job.state) { $Job.state.PSObject.Properties[$Name] } else { $null }
    if ($property) {
        return $property.Value
    }
    return $Default
}

function New-DlJobDownload {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $label = (ConvertTo-DlJobItem -Job $Job).label
    return [pscustomobject]@{ kind = 'job'; id = [string]$Job.id; title = [string]$Job.title; status = [string]$Job.effectiveStatus; label = $label; job = $Job; torrent = $null }
}

function New-DlTorrentDownload {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Torrent)

    $id = ([string]$Torrent.hash).Substring(0, $script:DL_DOWNLOAD_TORRENT_ID_LENGTH)
    $percent = '{0}%' -f [int][Math]::Floor(100 * [double]$Torrent.progress)
    $label = '{0}  torrent  {1}  {2}  {3}' -f $id, $Torrent.state, $percent, $Torrent.name
    return [pscustomobject]@{ kind = 'torrent'; id = $id; title = [string]$Torrent.name; status = [string]$Torrent.state; label = $label; job = $null; torrent = $Torrent }
}

function Test-DlWordsMatch {
    # True when every query word is a whole word of the text (both normalised by ConvertTo-DlMatchKey).
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string[]]$Word,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )

    $textWords = @((ConvertTo-DlMatchKey -Text $Text) -split ' ')
    foreach ($word in $Word) {
        if ($textWords -notcontains $word) {
            return $false
        }
    }
    return $true
}

function Test-DlJobOwnsTorrent {
    # A rom job that has not completed and added this torrent itself.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][string]$Hash)

    return ($Job.tool -eq 'rom' -and $Job.status -ne 'completed' -and
        [bool](Get-DlJobStateValue -Job $Job -Name 'owned' -Default $false) -and
        [string](Get-DlJobStateValue -Job $Job -Name 'hash' -Default '') -eq $Hash)
}

function Test-DlDownloadApplies {
    # Whether the action makes sense for the download right now; used to narrow several matches to one.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]$Download,
        [Parameter(Mandatory)][ValidateSet('pause', 'resume', 'remove')][string]$Action
    )

    $stopped = $Download.status -match $script:DL_DOWNLOAD_STOPPED_PATTERN
    switch ($Action) {
        'pause' {
            if ($Download.kind -eq 'job') { return ($script:DL_DOWNLOAD_ACTIVE_JOB -contains $Download.status) }
            return ([double]$Download.torrent.progress -lt 1 -and -not $stopped)
        }
        'resume' {
            if ($Download.kind -eq 'job') { return ($script:DL_DOWNLOAD_RESUMABLE_JOB -contains $Download.status) }
            return [bool]$stopped
        }
        default { return $true }
    }
}

function Find-DlDownload {
    <#
    .SYNOPSIS
    Finds the jobs and torrents a query means. Returns Match (the downloads), ByName and TorrentsSearched.
    .DESCRIPTION
    A job id finds that job. Otherwise 12 to 40 hex characters find torrents whose hash starts with them, and
    anything else matches names: every query word must be a whole word of the title. Several matches are
    narrowed to those the action applies to (when any are). Throws a usage error for a query with no words.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][ValidateSet('pause', 'resume', 'remove')][string]$Action
    )

    $text = $Query.Trim().ToLowerInvariant()
    $words = @((ConvertTo-DlMatchKey -Text $text) -split ' ' | Where-Object { $_ })
    if ($words.Count -eq 0) {
        throw (New-DlUsageError -Message 'Say which download: its id, or some words of its name.')
    }
    if ($text -match '^[0-9a-f]{12}$') {
        try {
            return [pscustomobject]@{ match = @(New-DlJobDownload -Job (Get-DlJob -Id $text)); byName = $false; torrentsSearched = $true }
        } catch [System.IO.FileNotFoundException] {
            Write-DlLog -Level DEBUG -Message "No job $text; looking for a torrent."
        }
    }
    $byId = $text -match $script:DL_DOWNLOAD_ID_PATTERN
    $allJobs = @(Get-DlJobList)
    $torrents = @()
    $searched = $true
    try {
        $torrents = @(Get-QBittorrentTorrent -BaseUrl (Get-DlQBittorrentUrl))
    } catch {
        $searched = $false
        Write-DlLog -Level DEBUG -Message "Torrents were not searched: $($_.Exception.Message)"
    }
    $jobs = @()
    if ($byId) {
        $torrents = @($torrents | Where-Object { ([string]$_.hash).ToLowerInvariant().StartsWith($text, [System.StringComparison]::Ordinal) })
    } else {
        $jobs = @($allJobs | Where-Object { Test-DlWordsMatch -Word $words -Text ([string]$_.title) })
        $torrents = @($torrents | Where-Object { Test-DlWordsMatch -Word $words -Text ([string]$_.name) })
    }
    $found = @($jobs | ForEach-Object { New-DlJobDownload -Job $_ })
    foreach ($torrent in $torrents) {
        $owner = @($allJobs | Where-Object { Test-DlJobOwnsTorrent -Job $_ -Hash ([string]$torrent.hash) }) | Select-Object -First 1
        if (-not $owner) {
            $found += New-DlTorrentDownload -Torrent $torrent
        } elseif (@($found | Where-Object { $_.id -eq $owner.id }).Count -eq 0) {
            $found += New-DlJobDownload -Job $owner
        }
    }
    if ($found.Count -gt 1) {
        $applicable = @($found | Where-Object { Test-DlDownloadApplies -Download $_ -Action $Action })
        if ($applicable.Count -gt 0) {
            $found = $applicable
        }
    }
    return [pscustomobject]@{ match = @($found); byName = -not $byId; torrentsSearched = $searched }
}

function New-DlDownloadList {
    # A listed result of downloads (id, kind, status, label), for a query that did not pick exactly one.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)][string]$Message,
        [Parameter(Mandatory)][object[]]$Download
    )

    $items = @($Download | ForEach-Object { [pscustomobject]@{ kind = $_.kind; id = $_.id; title = $_.title; status = $_.status; label = $_.label } })
    return (New-DlResult -Tool $Tool -Status listed -Title $Query -Message $Message -Data @{ items = $items })
}

function Select-DlDownload {
    <#
    .SYNOPSIS
    Picks the one download a query means. Returns Download, or Result when there is not exactly one (not found, or the matches listed with nothing changed).
    .PARAMETER NeedsId
    The action may only be done by id (dl remove --files): a name lists its matches and changes nothing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][ValidateSet('pause', 'resume', 'remove')][string]$Action,
        [Parameter(Mandatory)][string]$Query,
        [switch]$NeedsId
    )

    $found = Find-DlDownload -Query $Query -Action $Action
    $count = @($found.match).Count
    if ($count -eq 0) {
        $message = "No download matches '$Query'."
        if (-not $found.torrentsSearched) { $message += ' qBittorrent did not answer, so torrents could not be searched.' }
        return [pscustomobject]@{ Download = $null; Result = (New-DlResult -Tool $Tool -Status notFound -Title $Query -Message $message) }
    }
    if ($NeedsId -and $found.byName) {
        $message = "This needs an id. Nothing was changed. Repeat with the id of the one you mean: dl $Action <id> --files"
        return [pscustomobject]@{ Download = $null; Result = (New-DlDownloadList -Tool $Tool -Query $Query -Message $message -Download $found.match) }
    }
    if ($count -gt 1) {
        $message = "$count downloads match. Nothing was changed. Use an id: dl $Action <id>"
        return [pscustomobject]@{ Download = $null; Result = (New-DlDownloadList -Tool $Tool -Query $Query -Message $message -Download $found.match) }
    }
    return [pscustomobject]@{ Download = $found.match[0]; Result = $null }
}

function Remove-DlFileWithRetry {
    # Deletes a file (and qBittorrent's .!qB twin); qBittorrent lets go of its handles a moment after a removal, so a locked file is retried. True when something was deleted.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path)

    $deleted = $false
    foreach ($candidate in @($Path, "$Path.!qB")) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            continue
        }
        for ($attempt = 1; ; $attempt++) {
            try {
                Remove-Item -LiteralPath $candidate -Force -ErrorAction Stop
                $deleted = $true
                break
            } catch {
                if ($attempt -ge $script:DL_DOWNLOAD_DELETE_ATTEMPTS) {
                    Write-DlLog -Level WARN -Message "Could not delete '$candidate': $($_.Exception.Message)"
                    break
                }
                Wait-DlDelay -Seconds 1
            }
        }
    }
    return $deleted
}

function Remove-DlEmptyTorrentFolder {
    # The torrent's own top folder, once no file is left in it. Never the save path itself.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SavePath,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$File
    )

    $names = @($File | ForEach-Object { [string]$_.name })
    if ($names.Count -eq 0 -or @($names | Where-Object { $_ -notmatch '[\\/]' }).Count -gt 0) {
        return
    }
    $tops = @($names | ForEach-Object { ($_ -split '[\\/]')[0] } | Select-Object -Unique)
    if ($tops.Count -ne 1) {
        return
    }
    $folder = Join-Path $SavePath $tops[0]
    if (-not (Test-DlPathInside -Path $folder -Root $SavePath) -or -not (Test-Path -LiteralPath $folder -PathType Container)) {
        return
    }
    if (@(Get-ChildItem -LiteralPath $folder -Recurse -File -Force).Count -eq 0) {
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Remove-DlTorrentDownload {
    <#
    .SYNOPSIS
    Removes a torrent from qBittorrent and deletes its unfinished files; -DeleteFiles deletes the finished files too. Returns a sentence saying what happened.
    .DESCRIPTION
    Unfinished means progress above 0 and below 1: a file at 0 can be data qBittorrent has not checked yet, so it
    stays. Nothing is deleted while qBittorrent is checking or moving the torrent. Only paths strictly inside the
    save path are deleted.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Torrent,
        [switch]$DeleteFiles
    )

    $baseUrl = Get-DlQBittorrentUrl
    $hash = [string]$Torrent.hash
    $save = [string]$Torrent.save_path
    if ($DeleteFiles) {
        Remove-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash -DeleteFiles
        # qBittorrent deletes the files a moment after the removal.
        for ($try = 1; $try -le $script:DL_DOWNLOAD_DELETE_ATTEMPTS -and $save -and (Test-Path -LiteralPath $save -PathType Container) -and @(Get-ChildItem -LiteralPath $save -Force).Count -gt 0; $try++) {
            Wait-DlDelay -Seconds 1
        }
        Remove-DlEmptyShowFolder -Path $save
        return 'Removed from qBittorrent, with all its files.'
    }
    $settled = [string]$Torrent.state -notmatch 'checking' -and [string]$Torrent.state -ne 'moving'
    $files = @()
    $partial = @()
    if ($settled) {
        $files = @(Get-QBittorrentFile -BaseUrl $baseUrl -Hash $hash)
        $partial = @($files | Where-Object { [double]$_.progress -gt 0 -and [double]$_.progress -lt 1 })
    }
    Remove-QBittorrentTorrent -BaseUrl $baseUrl -Hash $hash
    $deleted = 0
    foreach ($file in $partial) {
        $path = Join-Path $save ([string]$file.name)
        if (-not (Test-DlPathInside -Path $path -Root $save)) {
            Write-DlLog -Level WARN -Message "Left '$($file.name)' alone: it is not inside $save."
            continue
        }
        if (Remove-DlFileWithRetry -Path $path) { $deleted++ }
    }
    Remove-DlEmptyTorrentFolder -SavePath $save -File $files
    Remove-DlEmptyShowFolder -Path $save
    if (-not $settled) {
        return "Removed from qBittorrent. It was being checked or moved, so no file was deleted. Files stay in $save."
    }
    return "Removed from qBittorrent. Deleted $deleted unfinished file(s). Finished files stay in $save."
}
