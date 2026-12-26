# dl link: the file a pasted link leads to, saved into the Downloads folder by a background job.
# Magnet and .torrent links go to qBittorrent instead.

$script:LINK_PATTERN = '^(https?://|magnet:\?)'
$script:LINK_PAGE_TYPES = @('text/html', 'application/xhtml+xml')
$script:LINK_TORRENT_TYPE = 'application/x-bittorrent'

function Get-LinkSource {
    # What the link serves now: the address to download, its name and its size (0 when unknown).
    # A web page is refused, so a login or error page never gets saved as the file.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Url)

    $id = Get-PixelDrainId -Uri $Url
    if ($id) {
        $file = Get-PixelDrainFile -Id $id
        return [pscustomobject]@{ Uri = $file.Uri; Name = $file.Name; Size = [long]$file.Size; ContentType = '' }
    }
    $info = Get-DlRemoteFile -Uri $Url
    if ($script:LINK_PAGE_TYPES -contains $info.ContentType -and -not $info.IsAttachment) {
        throw 'This link opens a web page, not a file. Copy the address of the download button itself.'
    }
    return [pscustomobject]@{ Uri = $Url; Name = $info.Name; Size = [long]$info.Length; ContentType = $info.ContentType }
}

function Get-LinkMagnetTitle {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Url)

    $match = [regex]::Match($Url, '[?&]dn=([^&]*)')
    if ($match.Success -and $match.Groups[1].Value) {
        return [uri]::UnescapeDataString($match.Groups[1].Value.Replace('+', ' '))
    }
    return 'magnet link'
}

function Find-LinkJob {
    # The earlier job for this link and folder that has not completed, or $null.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$Folder
    )

    $jobs = @(Get-DlJobList | Where-Object { $_.tool -eq 'link' -and $_.state.url -eq $Url -and $_.destination -eq $Folder -and $_.effectiveStatus -ne 'completed' })
    return $jobs | Select-Object -First 1
}

function New-LinkStartedResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JobId,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][long]$Bytes
    )

    $name = Split-Path -Leaf $Path
    $data = @{ jobId = $JobId; destination = $Folder; path = $Path }
    if ($Bytes -gt 0) {
        $data.bytes = $Bytes
        $data.size = Format-DlBytes -Bytes $Bytes
    }
    return (New-DlResult -Tool 'link' -Status started -Title $name -Message "Check: dl status $JobId" -Data $data)
}

function New-LinkReservation {
    # The first free "name", "name (2).ext"... with an empty .part created to claim it: two links with one
    # file name must never share a .part, or a resume would join two different files.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Name
    )

    Initialize-DlDirectory -Path $Folder | Out-Null
    $target = Join-Path $Folder $Name
    for ($n = 2; (Test-Path -LiteralPath $target) -or (Test-Path -LiteralPath "$target.part"); $n++) {
        $target = Join-Path $Folder ('{0} ({1}){2}' -f [System.IO.Path]::GetFileNameWithoutExtension($Name), $n, [System.IO.Path]::GetExtension($Name))
    }
    New-Item -ItemType File -Path "$target.part" | Out-Null
    return $target
}

function Invoke-DlLink {
    <#
    .SYNOPSIS
    Downloads the file a pasted link leads to, in a background job.
    .DESCRIPTION
    Saves into the Downloads folder (or --dest) under the name the server gives, never over a file already
    there. Check the job with dl status <id>. A magnet or .torrent link goes to qBittorrent. A link with an & in it must be
    in quotes. Writing dl <link> is the same as dl link <link>.
    .PARAMETER Url
    The http(s) or magnet link.
    .PARAMETER Dest
    The folder to save into; the default is the Downloads folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Url,
        [string]$Dest
    )

    if ($Url -notmatch $script:LINK_PATTERN) {
        throw (New-DlUsageError -Message "'$Url' is not a link: it must start with http://, https:// or magnet:?")
    }
    $folder = Resolve-DlDestination -Media download -Override $Dest
    if ($Url -match '^magnet:') {
        return (Add-DlTorrent -Tool 'link' -Title (Get-LinkMagnetTitle -Url $Url) -Uri $Url -SavePath $folder)
    }
    $source = Get-LinkSource -Url $Url
    if ($source.ContentType -eq $script:LINK_TORRENT_TYPE -or $source.Name -like '*.torrent') {
        return (Add-DlTorrent -Tool 'link' -Title $(if ($source.Name) { $source.Name } else { 'torrent file' }) -Uri $Url -SavePath $folder)
    }
    $name = ConvertTo-DlSafeName -Text $(if ($source.Name) { $source.Name } else { 'download' })
    $earlier = Find-LinkJob -Url $Url -Folder $folder
    if ($earlier) {
        if ($earlier.effectiveStatus -in @('failed', 'orphaned', 'paused')) {
            Resume-DlJob -Id $earlier.id | Out-Null
        }
        return (New-LinkStartedResult -JobId $earlier.id -Folder $folder -Path ([string]$earlier.state.path) -Bytes ([long]$earlier.state.sizeBytes))
    }
    $existing = Join-Path $folder $name
    if ($source.Size -gt 0 -and (Get-DlFileLength -Path $existing) -eq $source.Size) {
        return (New-DlResult -Tool 'link' -Status upToDate -Title $name -Message "Already downloaded: $existing" -Data @{ paths = @($existing); destination = $folder })
    }
    $path = New-LinkReservation -Folder $folder -Name $name
    $title = Split-Path -Leaf $path
    $state = @{ url = $Url; path = $path; sizeBytes = $source.Size }
    $job = New-DlJob -Tool 'link' -Title $title -Destination $folder -Unit bytes -Total $source.Size -State $state
    Start-DlJob -Job $job | Out-Null
    $size = if ($source.Size -gt 0) { " ($(Format-DlBytes -Bytes $source.Size))" } else { '' }
    Write-DlLog -Level SUCCESS -Message "Background job started: $title$size"
    return (New-LinkStartedResult -JobId $job.id -Folder $folder -Path $path -Bytes $source.Size)
}

function Invoke-DlLinkJob {
    <#
    .SYNOPSIS
    The link worker: downloads the file into the path the job reserved, resuming its .part.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $path = [string]$Job.state.path
    $source = Get-LinkSource -Url ([string]$Job.state.url)
    $part = "$path.part"
    $known = [long]$Job.state.sizeBytes
    # The file behind the link changed: continuing the .part would join two different files.
    if ((Get-DlFileLength -Path $part) -gt 0 -and $known -gt 0 -and $source.Size -gt 0 -and $source.Size -ne $known) {
        Remove-Item -LiteralPath $part -Force
    }
    if ($source.Size -gt 0) {
        $Job.state.sizeBytes = $source.Size
    }
    Write-DlLog -Level INFO -Message "Worker started: $($Job.title)"
    # A plain scriptblock, not a closure: it finds $Job in this function's scope.
    $progress = { param($done, $total) Update-DlJobProgress -Job $Job -Done $done -Total $total }
    $file = Save-DlHttpFile -Uri $source.Uri -Path $path -OnProgress $progress
    $Job.state.sizeBytes = [long]$file.Bytes
    Update-DlJobProgress -Job $Job -Done $file.Bytes -Total $file.Bytes -Force
    Write-DlLog -Level SUCCESS -Message "Saved $($Job.title) ($(Format-DlBytes -Bytes $file.Bytes))"
    return @{ Status = 'completed'; Message = "Saved to $path" }
}

function Invoke-DlLinkControl {
    <#
    .SYNOPSIS
    dl pause and dl remove for a link job: remove deletes the unfinished .part file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)][ValidateSet('check', 'pause', 'remove')][string]$Action
    )

    if ($Action -eq 'remove') {
        Remove-Item -LiteralPath "$([string]$Job.state.path).part" -Force -ErrorAction SilentlyContinue
    }
}

Register-DlCommand -Name 'link' -Function 'Invoke-DlLink' -Summary 'The file a link leads to (or just: dl <link>)' -Worker 'Invoke-DlLinkJob' -Control 'Invoke-DlLinkControl'
