# The manga background worker: one chapter at a time, each held in memory and written as one .cbz.
# Resumable (a done chapter, or one whose .cbz is on disk, is skipped) and one failing chapter does
# not stop the rest.

$script:MANGA_DEFAULT_IMAGE_EXTENSION = 'jpg'

function ConvertTo-MangaChapter {
    # A job item back to the chapter shape the filing and ComicInfo code takes.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Item)

    return [pscustomobject]@{ Id = $Item.id; Label = $Item.label; NumberText = $Item.number; IsSpecial = [bool]$Item.special }
}

function Get-MangaImageExtension {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Url)

    $extension = [regex]::Match($Url, '(?i)\.(png|jpe?g|webp|gif|avif)(?:\?|$)').Groups[1].Value.ToLowerInvariant()
    if ($extension) {
        return $extension
    }
    return $script:MANGA_DEFAULT_IMAGE_EXTENSION
}

function Read-MangaPage {
    # Every page of a chapter as name -> bytes in reading order; throws naming the page that failed.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Chapter,
        [Parameter(Mandatory)][string[]]$PageUrl
    )

    $pages = [ordered]@{}
    $number = 0
    foreach ($address in $PageUrl) {
        $number++
        try {
            $bytes = Get-WeebCentralImageBytes -Uri $address
        } catch {
            throw "Page $number of $($Chapter.Label) failed: $address - $($_.Exception.Message)"
        }
        $pages[('{0:D3}.{1}' -f $number, (Get-MangaImageExtension -Url $address))] = $bytes
    }
    return $pages
}

function Save-MangaChapter {
    # Downloads one chapter into memory and writes its .cbz; nothing is written when any page fails. Returns the file's bytes.
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)]$Job,
        [Parameter(Mandatory)]$Chapter,
        [Parameter(Mandatory)][string]$Path
    )

    $urls = @(Get-WeebCentralImageUrl -ChapterId $Chapter.Id)
    if ($urls.Count -eq 0) {
        throw "No page images for $($Chapter.Label)."
    }
    $pages = Read-MangaPage -Chapter $Chapter -PageUrl $urls
    $info = New-MangaComicInfo -Series $Job.state.series -Chapter $Chapter -Shelf $Job.state.shelf -PageCount $pages.Count
    $entries = [ordered]@{ 'ComicInfo.xml' = $script:DL_UTF8_NO_BOM.GetBytes($info) }
    foreach ($name in $pages.Keys) {
        $entries[$name] = $pages[$name]
    }
    Save-DlZipArchive -Path $Path -Entries $entries -Store
    return (Get-DlFileLength -Path $Path)
}

function Get-MangaOutcome {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Items,
        [Parameter(Mandatory)][string]$Folder
    )

    $failed = @($Items | Where-Object { $_.status -ne 'done' })
    if ($failed.Count -eq 0) {
        return @{ Status = 'completed'; Message = "$($Items.Count) chapters in $Folder" }
    }
    $labels = ($failed | ForEach-Object { $_.label }) -join ', '
    return @{ Status = 'failed'; Message = "$($failed.Count) of $($Items.Count) chapters failed: $labels" }
}

function Wait-MangaChapterDelay {
    [CmdletBinding()]
    param()

    $delayMs = [int](Get-DlConfig -Section 'manga').chapterDelayMs
    if ($delayMs -gt 0) {
        Wait-DlDelay -Seconds ($delayMs / 1000)
    }
}

function Invoke-DlMangaJob {
    <#
    .SYNOPSIS
    The manga worker: saves every chapter of the job that is not done yet and reports the outcome.
    .DESCRIPTION
    Returns @{ Status = 'completed' } only when every chapter is saved, else failed naming the
    chapters that were not. A chapter that fails is recorded on its item and the loop goes on. A
    chapter whose .cbz is already on disk counts as done. Pauses manga.chapterDelayMs between
    downloaded chapters.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $folder = Initialize-DlDirectory -Path $Job.destination
    $items = @($Job.state.items)
    $done = @($items | Where-Object { $_.status -eq 'done' }).Count
    Update-DlJobProgress -Job $Job -Done $done -Total $items.Count -Current '' -Message 'downloading' -Force
    Write-DlLog -Level INFO -Message "Worker started: $($Job.title) ($($items.Count) chapters)"
    $first = $true
    foreach ($item in $items) {
        if ($item.status -eq 'done') {
            continue
        }
        $chapter = ConvertTo-MangaChapter -Item $item
        $path = Get-MangaChapterPath -Folder $folder -Series $Job.state.seriesName -Chapter $chapter
        if (Test-Path -LiteralPath $path) {
            $item.status = 'done'
            $done++
            Write-DlLog -Level DEBUG -Message "Skipping $($item.label): already saved"
            Update-DlJobProgress -Job $Job -Done $done -Force
            continue
        }
        if (-not $first) {
            Wait-MangaChapterDelay
        }
        $first = $false
        Update-DlJobProgress -Job $Job -Current $item.label -Force
        try {
            $bytes = Save-MangaChapter -Job $Job -Chapter $chapter -Path $path
            $item.status = 'done'
            $item.error = ''
            $done++
            Write-DlLog -Level SUCCESS -Message "Saved $($item.label) ($(Format-DlBytes -Bytes $bytes))"
        } catch {
            $item.status = 'failed'
            $item.error = $_.Exception.Message
            Write-DlLog -Level WARN -Message "$($item.label) failed: $($_.Exception.Message)"
        }
        Update-DlJobProgress -Job $Job -Done $done -Current '' -Force
    }
    return (Get-MangaOutcome -Items $items -Folder $folder)
}
