# dl episode-folder <release name...> --root <library>: the show folder a release is filed in. Read-only; the
# sys-mon watchdog calls it (with --json) to file loose episodes, so its status and paths[0] are a contract.

function Invoke-DlEpisodeFolder {
    <#
    .SYNOPSIS
    Prints the folder a release belongs in under a library folder, without creating anything.
    .DESCRIPTION
    TV gives <root>\<Show>\Season NN (or <root>\<Show> for a complete series); --anime gives <root>\<Show>.
    An existing show folder (also with a year suffix) is reused. notFound means no show name can be read
    from the release name.
    .PARAMETER ReleaseName
    The release or torrent name, e.g. Abbott.Elementary.S04E05.1080p.WEB.h264-ETHEL.
    .PARAMETER Root
    The library folder to file under.
    .PARAMETER Anime
    Use the anime layout: <root>\<Show>, no season folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$ReleaseName,
        [Parameter(Mandatory)][string]$Root,
        [switch]$Anime
    )

    if ([string]::IsNullOrWhiteSpace($ReleaseName) -or [string]::IsNullOrWhiteSpace($Root)) {
        throw (New-DlUsageError -Message 'A release name and --root are required.')
    }
    $folder = if ($Anime) {
        Get-AnimeSavePath -Root $Root -TorrentName $ReleaseName -Kind series
    } else {
        Get-TvSavePath -Root $Root -TorrentName $ReleaseName
    }
    if ($folder.TrimEnd('\', '/') -eq $Root.TrimEnd('\', '/')) {
        return (New-DlResult -Tool 'episode-folder' -Status notFound -Title $ReleaseName -Message "No show name could be read from '$ReleaseName'.")
    }
    return (New-DlResult -Tool 'episode-folder' -Status listed -Title $ReleaseName -Message "Folder: $folder" -Data @{ paths = @($folder) })
}

Register-DlCommand -Name 'episode-folder' -Function 'Invoke-DlEpisodeFolder' -Summary 'Show the library folder a release is filed in'
