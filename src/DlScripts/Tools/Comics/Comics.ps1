# dl comics: a Western comic from GetComics, downloaded by a background job into <root>/<Series>
# (ADR 0012: --list shows candidates, --pick chooses one).

$script:COMIC_LIST_MAX = 10

function Format-ComicLabel {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)][string]$Title,
        [AllowEmptyString()][string]$Size = '',
        [switch]$Default
    )

    $text = "[$Index] $Title"
    if ($Size) { $text += " ($Size)" }
    if ($Default) { $text += ' <- chosen without --pick' }
    return $text
}

function ConvertTo-ComicItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)]$Post,
        [Parameter(Mandatory)][string]$Folder,
        [switch]$Default
    )

    return [pscustomobject]@{
        index  = $Index
        title  = $Post.Title
        url    = $Post.Url
        size   = $Post.Size
        files  = @($Post.Items).Count
        path   = $Folder
        picked = [bool]$Default
        label  = Format-ComicLabel -Index $Index -Title $Post.Title -Size $Post.Size -Default:$Default
    }
}

function Get-ComicListItem {
    # --list without --all: the top candidates, each with the size its post reports.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Selection,
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Query
    )

    $index = 0
    foreach ($candidate in @($Selection.Ranked | Select-Object -First $script:COMIC_LIST_MAX)) {
        $index++
        $isPick = $Selection.Pick -and $candidate.Url -eq $Selection.Pick.Candidate.Url
        $post = if ($isPick) { $Selection.Pick.Post } else { Read-ComicPost -Url $candidate.Url }
        if (-not $post) {
            $post = [pscustomobject]@{ Title = $candidate.Title; Url = $candidate.Url; Size = ''; Items = @() }
        }
        $folder = Get-ComicSeriesFolder -Root $Root -Series $candidate.Series -Query $Query
        ConvertTo-ComicItem -Index $index -Post $post -Folder $folder -Default:$isPick
    }
}

function New-ComicListResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Parameter(Mandatory)]$Selection,
        [Parameter(Mandatory)][object[]]$Posts,
        [Parameter(Mandatory)][string]$Root,
        [switch]$All
    )

    if ($All) {
        $folder = Get-ComicSeriesFolder -Root $Root -Series $Selection.Pick.Candidate.Series -Query $Query
        $items = @(for ($i = 0; $i -lt $Posts.Count; $i++) { ConvertTo-ComicItem -Index ($i + 1) -Post $Posts[$i] -Folder $folder })
        $message = "$($items.Count) post(s) of the series would be downloaded into $folder."
    } else {
        $items = @(Get-ComicListItem -Selection $Selection -Root $Root -Query $Query)
        $message = "$($items.Count) candidate(s). Download one with: dl comics ""$Query"" --pick <n>"
    }
    return (New-DlResult -Tool 'comics' -Status listed -Title $Query -Message $message -Data @{ items = $items; destination = $Root })
}

function New-ComicJobItem {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Item)

    return [pscustomobject]@{ label = $Item.Label; dlsUrl = $Item.DlsUrl; sizeBytes = [long]$Item.SizeBytes; fileName = ''; status = 'pending'; error = '' }
}

function New-ComicStartedResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $bytes = [long]$Job.progress.total
    $data = @{ jobId = $Job.id; destination = $Job.destination; post = $Job.title; files = @($Job.state.items).Count; bytes = $bytes; size = (Format-DlBytes -Bytes $bytes) }
    return (New-DlResult -Tool 'comics' -Status started -Title $Job.title -Message "Check: dl status $($Job.id)" -Data $data)
}

function Start-ComicDownload {
    # Creates the job with every file listed up front, starts its worker and returns the started result.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Posts,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Series
    )

    $items = @($Posts | ForEach-Object { $_.Items } | ForEach-Object { New-ComicJobItem -Item $_ })
    $split = Split-DlJobItem -Tool 'comics' -Destination $Folder -Item $items -Key 'dlsUrl'
    if ($split.Free.Count -eq 0) {
        return (New-ComicStartedResult -Job $split.Job)
    }
    $items = @($split.Free)
    $bytes = [long](@($items | ForEach-Object { $_.sizeBytes } | Measure-Object -Sum).Sum)
    $title = if ($Posts.Count -eq 1) { $Posts[0].Title } else { "$Series ($($Posts.Count) posts)" }
    $state = @{ series = $Series; posts = @($Posts | ForEach-Object { $_.Title }); items = $items }
    $job = New-DlJob -Tool 'comics' -Title $title -Destination $Folder -Unit bytes -Total $bytes -State $state
    Start-DlJob -Job $job | Out-Null
    Write-DlLog -Level SUCCESS -Message "Background job started: $title ($($items.Count) files)"
    return (New-ComicStartedResult -Job $job)
}

function Invoke-DlComics {
    <#
    .SYNOPSIS
    A Western comic from GetComics, filed under <Comics>/<Series> by a background job.
    .DESCRIPTION
    Searches GetComics, picks the best post that has a direct download and starts a job that
    streams its files (resumable) and unpacks zip, rar and 7z packs. Check it with dl status <id>; a rerun while its job is unfinished returns that job. --list shows the
    numbered candidates and downloads nothing; --pick <n> downloads candidate n.
    .PARAMETER Query
    The title, or the address of a getcomics.org post.
    .PARAMETER Dest
    The library root to file under; the default is the drive registry's choice for comics.
    .PARAMETER All
    Every post of the matched series, oldest first, instead of the single best post.
    .PARAMETER List
    Show the numbered candidates (with --all, the posts that would be fetched) and download nothing.
    .PARAMETER Pick
    Download this candidate from the --list numbering instead of the first with a direct download.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query,
        [string]$Dest,
        [switch]$All,
        [switch]$List,
        [int]$Pick
    )

    $text = $Query.Trim()
    $chosen = if ($PSBoundParameters.ContainsKey('Pick')) { $Pick } else { $null }
    $root = Resolve-DlDestination -Media comic -Override $Dest
    Write-DlLog -Level INFO -Message "Looking for $text on GetComics"
    $selection = Get-ComicSelection -Query $text -Pick $chosen
    if (@($selection.Ranked).Count -eq 0) {
        return (New-DlResult -Tool 'comics' -Status notFound -Title $text -Message "Nothing found for $text on GetComics.")
    }
    if (-not $selection.Pick) {
        $number = [Math]::Min([Math]::Max([int]$chosen, 1), @($selection.Ranked).Count)
        $tried = @($selection.Ranked)[$number - 1]
        return (New-DlResult -Tool 'comics' -Status notFound -Title $text -Message "No direct download on $($tried.Url) (external hosts only).")
    }
    $posts = @($selection.Pick.Post)
    if ($All -and @($selection.Results).Count -gt 0) {
        $posts = @(Get-ComicSeriesPostList -Pick $selection.Pick -Results $selection.Results)
    }
    if ($List) {
        return (New-ComicListResult -Query $text -Selection $selection -Posts $posts -Root $root -All:$All)
    }
    $series = $selection.Pick.Candidate.Series
    $folder = Get-ComicSeriesFolder -Root $root -Series $series -Query $text
    return (Start-ComicDownload -Posts $posts -Folder $folder -Series $series)
}

function Invoke-DlComicsControl {
    <#
    .SYNOPSIS
    dl pause and dl remove for a comics job: remove deletes the .part files of items not done and the .unpack folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][ValidateSet('check', 'pause', 'remove')][string]$Action
    )

    if ($Action -ne 'remove') {
        return
    }
    foreach ($item in @($Job.state.items | Where-Object { $_.status -ne 'done' -and $_.fileName })) {
        Remove-Item -LiteralPath (Join-Path $Job.destination "$($item.fileName).part") -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath (Join-Path $Job.destination '.unpack') -Recurse -Force -ErrorAction SilentlyContinue
}

Register-DlCommand -Name 'comics' -Function 'Invoke-DlComics' -Summary 'Western comics from GetComics' -Worker 'Invoke-DlComicsJob' -Control 'Invoke-DlComicsControl'
