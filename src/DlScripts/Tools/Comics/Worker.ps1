# The comics background worker: downloads the files of a job one at a time, resumable. A done
# item is skipped, a .part file continues, and one failing file does not stop the rest.

$script:COMIC_EXTENSIONS = @('.cbz', '.cbr', '.cb7', '.pdf')
$script:COMIC_IMAGE_EXTENSIONS = @('.jpg', '.jpeg', '.png', '.webp', '.gif')
$script:COMIC_UNPACKABLE_PACKS = @('.rar', '.7z')

function Get-ComicDoneBytes {
    # What the finished items add up to. A resumed job starts from this, never from the saved
    # progress, or the bytes of the file that was streaming when it died would count twice.
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Items)

    return [long](@($Items | Where-Object { $_.status -eq 'done' } | ForEach-Object { [long]$_.sizeBytes } | Measure-Object -Sum).Sum)
}

function Get-ComicTotalBytes {
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Items)

    return [long](@($Items | ForEach-Object { [long]$_.sizeBytes } | Measure-Object -Sum).Sum)
}

function Resolve-ComicSource {
    # The file host's URI, the file name and the expected size for one item's dls link.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Item)

    $location = Resolve-GetComicsLink -DlsUrl $Item.dlsUrl
    $id = Get-PixelDrainId -Uri $location
    if ($id) {
        $file = Get-PixelDrainFile -Id $id
        return [pscustomobject]@{ Uri = $file.Uri; FileName = (ConvertTo-DlSafeName -Text $file.Name); Size = $file.Size }
    }
    $leaf = ($location -replace '[?#].*$', '').Split('/')[-1]
    return [pscustomobject]@{ Uri = $location; FileName = (ConvertTo-DlSafeName -Text ([uri]::UnescapeDataString($leaf))); Size = [long]$Item.sizeBytes }
}

function Expand-ComicPack {
    # Comic files go flat into the folder and the zip is deleted; an image-only zip becomes .cbz.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Folder
    )

    $name = Split-Path -Leaf $Path
    if (@(Get-DlZipEntryName -Path $Path -Filter $script:COMIC_EXTENSIONS).Count -gt 0) {
        $written = @(Expand-DlZipArchive -Path $Path -Destination $Folder -Filter $script:COMIC_EXTENSIONS -Flatten)
        Remove-Item -LiteralPath $Path -Force
        Write-DlLog -Level INFO -Message "Extracted $($written.Count) files from $name"
    } elseif (@(Get-DlZipEntryName -Path $Path -Filter $script:COMIC_IMAGE_EXTENSIONS).Count -gt 0) {
        Move-Item -LiteralPath $Path -Destination ([System.IO.Path]::ChangeExtension($Path, '.cbz')) -Force
        Write-DlLog -Level INFO -Message "$name holds only images: renamed to .cbz"
    } else {
        Write-DlLog -Level WARN -Message "$name holds no comic files: kept as downloaded"
    }
}

function Complete-ComicFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Folder
    )

    $extension = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($extension -eq '.zip') {
        Expand-ComicPack -Path $Path -Folder $Folder
    } elseif ($script:COMIC_UNPACKABLE_PACKS -contains $extension) {
        # shortcut: packs are kept as downloaded (no rar/7z reader built in), upgrade when a post ships one Kavita cannot read.
        Write-DlLog -Level WARN -Message "$(Split-Path -Leaf $Path) is a $extension pack: kept as downloaded, unpack it by hand"
    }
}

function Save-ComicItem {
    # Resolves and downloads one item, post-processes it and returns the bytes of the downloaded file.
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)]$Item,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][long]$DoneBytes
    )

    $source = Resolve-ComicSource -Item $Item
    $Item.fileName = $source.FileName
    if ($source.Size -gt 0) {
        $Item.sizeBytes = $source.Size
    }
    $path = Join-Path $Folder $source.FileName
    # A plain scriptblock, not a closure: it finds $Job and $DoneBytes in this function's scope.
    $progress = { param($done, $total) Update-DlJobProgress -Job $Job -Done ($DoneBytes + $done) -Total (Get-ComicTotalBytes -Items @($Job.state.items)) }
    $file = Save-DlHttpFile -Uri $source.Uri -Path $path -OnProgress $progress
    Write-DlLog -Level SUCCESS -Message "Saved $($source.FileName) ($(Format-DlBytes -Bytes $file.Bytes))"
    $Item.sizeBytes = [long]$file.Bytes
    Complete-ComicFile -Path $path -Folder $Folder
    return [long]$file.Bytes
}

function Get-ComicOutcome {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Items,
        [Parameter(Mandatory)][string]$Folder
    )

    $failed = @($Items | Where-Object { $_.status -ne 'done' })
    if ($failed.Count -eq 0) {
        return @{ Status = 'completed'; Message = "$($Items.Count) files saved to $Folder" }
    }
    $names = ($failed | ForEach-Object { $_.label }) -join ', '
    return @{ Status = 'failed'; Message = "$($failed.Count) of $($Items.Count) files failed: $names" }
}

function Invoke-DlComicsJob {
    <#
    .SYNOPSIS
    The comics worker: downloads every item of the job that is not done yet and reports the outcome.
    .DESCRIPTION
    Returns @{ Status = 'completed' } only when every file is saved, else failed naming the files
    that were not. An item that fails is recorded on the item and the loop goes on.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $folder = Initialize-DlDirectory -Path $Job.destination
    $items = @($Job.state.items)
    $doneBytes = Get-ComicDoneBytes -Items $items
    Update-DlJobProgress -Job $Job -Done $doneBytes -Total (Get-ComicTotalBytes -Items $items) -Current '' -Message 'downloading' -Force
    Write-DlLog -Level INFO -Message "Worker started: $($Job.title) ($($items.Count) files)"
    foreach ($item in $items) {
        if ($item.status -eq 'done') {
            continue
        }
        Update-DlJobProgress -Job $Job -Current $item.label -Force
        try {
            $doneBytes += Save-ComicItem -Job $Job -Item $item -Folder $folder -DoneBytes $doneBytes
            $item.status = 'done'
            $item.error = ''
        } catch {
            $item.status = 'failed'
            $item.error = $_.Exception.Message
            Write-DlLog -Level WARN -Message "$($item.label) failed: $($_.Exception.Message)"
        }
        Update-DlJobProgress -Job $Job -Done $doneBytes -Total (Get-ComicTotalBytes -Items $items) -Current '' -Force
    }
    return (Get-ComicOutcome -Items $items -Folder $folder)
}
