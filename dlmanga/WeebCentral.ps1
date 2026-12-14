# Weeb Central client and the chapter writer for dlmanga: search, series page, chapter list,
# page images, ComicInfo.xml and the .cbz file itself, plus the background worker loop.
#
# Every network call goes through Get-WeebCentralPage (HTML) or Get-MangaImageBytes (one page
# image), so the tests mock those two and read fixtures from dlmanga/tests/fixtures/.
#
# Needs lib/Platform.ps1 (Join-DlPath) and Write-Log; the worker also needs Jobs.ps1.

$script:WC_BASE = 'https://weebcentral.com'

# One desktop browser User-Agent for every request this tool makes (nyaa uses it too).
$script:MANGA_USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'

# --- Text helpers -------------------------------------------------------------

# Lowercase, punctuation stripped, whitespace collapsed: the form titles are compared in.
function ConvertTo-MangaKey {
    param([string]$Text)
    if (-not $Text) { return '' }
    $t = [System.Net.WebUtility]::HtmlDecode($Text).ToLowerInvariant()
    $t = $t -replace '[^a-z0-9]+', ' '
    return $t.Trim()
}

# Drop tags, decode entities, collapse whitespace.
function ConvertTo-MangaPlainText {
    param([string]$Html)
    if (-not $Html) { return '' }
    $t = [regex]::Replace($Html, '<[^>]*>', ' ')
    $t = [System.Net.WebUtility]::HtmlDecode($t)
    return ([regex]::Replace($t, '\s+', ' ')).Trim()
}

# --- HTTP seam ----------------------------------------------------------------

# GET (or POST when -Form is given) a Weeb Central page and return its body as UTF-8 text.
# htmx endpoints answer with a fragment only when HX-Request is set.
function Get-WeebCentralPage {
    param([Parameter(Mandatory)][string]$Url, [hashtable]$Form)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $args2 = @{
        Uri = $Url; UseBasicParsing = $true; UserAgent = $script:MANGA_USER_AGENT
        Headers = @{ 'HX-Request' = 'true' }; TimeoutSec = 30
    }
    if ($Form) { $args2.Method = 'POST'; $args2.Body = $Form }
    $r = Invoke-WebRequest @args2
    # The body has no charset, so .Content would be read as Latin-1 on Windows PowerShell.
    return [System.Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
}

# One page image, held in memory. 3 tries, 2 s then 4 s apart. $null when it never arrived.
function Get-MangaImageBytes {
    param([Parameter(Mandatory)][string]$Url)
    for ($try = 1; $try -le 3; $try++) {
        try {
            $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -UserAgent $script:MANGA_USER_AGENT -TimeoutSec 60
            $bytes = $r.RawContentStream.ToArray()
            if ($bytes.Length -gt 0) { return ,$bytes }
        } catch {
            Write-Log "Image fetch failed (try $try): $Url - $($_.Exception.Message)" 'DEBUG'
        }
        if ($try -lt 3) { Start-Sleep -Seconds (2 * $try) }
    }
    return $null
}

# --- Search -------------------------------------------------------------------

function ConvertFrom-WeebCentralSearch {
    param([string]$Html)
    $out = @()
    if (-not $Html) { return $out }
    $rx = '<a\s+href="https://weebcentral\.com/series/([0-9A-Za-z]+)/([^"]*)"[^>]*>(.*?)</a>'
    foreach ($m in [regex]::Matches($Html, $rx, 'Singleline')) {
        $title = ConvertTo-MangaPlainText $m.Groups[3].Value
        if (-not $title) { continue }
        $out += [PSCustomObject]@{
            Id    = $m.Groups[1].Value
            Slug  = $m.Groups[2].Value
            Title = $title
            Url   = "$($script:WC_BASE)/series/$($m.Groups[1].Value)"
        }
    }
    return $out
}

# Exact normalized title first, else the first hit containing every query word, else $null.
function Select-WeebCentralMatch {
    param([object[]]$Results, [string]$Query)
    $q = ConvertTo-MangaKey $Query
    if (-not $q) { return $null }
    foreach ($r in $Results) { if ((ConvertTo-MangaKey $r.Title) -eq $q) { return $r } }
    $words = @($q -split ' ')
    foreach ($r in $Results) {
        $k = ' ' + (ConvertTo-MangaKey $r.Title) + ' '
        if (@($words | Where-Object { $k.Contains(" $_ ") }).Count -eq $words.Count) { return $r }
    }
    return $null
}

function Find-WeebCentralSeries {
    param([Parameter(Mandatory)][string]$Query)
    $html = Get-WeebCentralPage -Url "$($script:WC_BASE)/search/simple?location=main" -Form @{ text = $Query }
    return (Select-WeebCentralMatch -Results @(ConvertFrom-WeebCentralSearch $html) -Query $Query)
}

# --- Series page --------------------------------------------------------------

# The inner HTML of the <li> that starts with <strong>Label ...</strong>, or '' when absent.
function Get-WeebCentralField {
    param([string]$Html, [string]$Label)
    $m = [regex]::Match($Html, '<strong>\s*' + [regex]::Escape($Label) + '[^<]*</strong>(.*?)</li>', 'Singleline,IgnoreCase')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

# Link texts when the field is a list of links, else the comma-split plain text.
function Get-WeebCentralList {
    param([string]$FieldHtml)
    $items = @([regex]::Matches($FieldHtml, '<a\b[^>]*>(.*?)</a>', 'Singleline') |
        ForEach-Object { ConvertTo-MangaPlainText $_.Groups[1].Value } | Where-Object { $_ })
    if ($items.Count -eq 0) {
        $items = @((ConvertTo-MangaPlainText $FieldHtml) -split '\s*,\s*' | Where-Object { $_ })
    }
    return $items
}

function ConvertFrom-WeebCentralSeries {
    param([string]$Html, [Parameter(Mandatory)][string]$Id)
    $h1 = [regex]::Match($Html, '<h1[^>]*>(.*?)</h1>', 'Singleline')
    $desc = [regex]::Match($Html, '<strong>\s*Description\s*</strong>\s*<p[^>]*>(.*?)</p>', 'Singleline,IgnoreCase')
    $year = [regex]::Match((ConvertTo-MangaPlainText (Get-WeebCentralField $Html 'Released')), '\d{4}')
    return [PSCustomObject]@{
        Id          = $Id
        Url         = "$($script:WC_BASE)/series/$Id"
        Title       = (ConvertTo-MangaPlainText $h1.Groups[1].Value)
        Authors     = @(Get-WeebCentralList (Get-WeebCentralField $Html 'Author(s)'))
        Tags        = @(Get-WeebCentralList (Get-WeebCentralField $Html 'Tags(s)'))
        Type        = (ConvertTo-MangaPlainText (Get-WeebCentralField $Html 'Type'))
        Status      = (ConvertTo-MangaPlainText (Get-WeebCentralField $Html 'Status'))
        Year        = $(if ($year.Success) { [int]$year.Value } else { $null })
        Description = (ConvertTo-MangaPlainText $desc.Groups[1].Value)
    }
}

function Get-WeebCentralSeries {
    param([Parameter(Mandatory)][string]$Id)
    return (ConvertFrom-WeebCentralSeries -Html (Get-WeebCentralPage -Url "$($script:WC_BASE)/series/$Id") -Id $Id)
}

# --- Chapter list -------------------------------------------------------------

# Entries come newest first on the site; the result is ascending. Number is a [double] for a
# plain "Chapter N" style label (NumberText is its invariant text), $null for a special.
function ConvertFrom-WeebCentralChapterList {
    param([string]$Html)
    $out = @()
    if (-not $Html) { return $out }
    $rx = 'href="/chapters/([0-9A-Za-z]+)"(?:(?!href="/chapters/).)*?<span class="">([^<]*)</span>'
    $seen = @{}
    foreach ($m in [regex]::Matches($Html, $rx, 'Singleline')) {
        $id = $m.Groups[1].Value
        if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        $label = ConvertTo-MangaPlainText $m.Groups[2].Value
        $num = $null; $text = ''
        $n = [regex]::Match($label, '^(?:Chapter|Episode|Ch\.?|Ep\.?)\s*(\d+(?:\.\d+)?)$', 'IgnoreCase')
        if ($n.Success) {
            $num = [double]::Parse($n.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
            $text = $num.ToString([Globalization.CultureInfo]::InvariantCulture)
        }
        $out += [PSCustomObject]@{ Id = $id; Label = $label; Number = $num; NumberText = $text; IsSpecial = ($null -eq $num) }
    }
    [array]::Reverse($out)
    return $out
}

function Get-WeebCentralChapters {
    param([Parameter(Mandatory)][string]$SeriesId)
    return @(ConvertFrom-WeebCentralChapterList (Get-WeebCentralPage -Url "$($script:WC_BASE)/series/$SeriesId/full-chapter-list"))
}

# A range keeps only numbered chapters inside it; with no range everything stays, specials too.
function Select-MangaChapters {
    param([object[]]$Chapters, $From = $null, $To = $null)
    if ($null -eq $From -and $null -eq $To) { return @($Chapters) }
    return @($Chapters | Where-Object {
        -not $_.IsSpecial -and
        ($null -eq $From -or $_.Number -ge $From) -and
        ($null -eq $To   -or $_.Number -le $To)
    })
}

# --- Page images --------------------------------------------------------------

# Absolute https image URLs from <img src>, in page order, duplicates dropped. The site's own
# placeholder (/static/...) is relative, so it never matches.
function ConvertFrom-WeebCentralImages {
    param([string]$Html)
    $urls = @()
    foreach ($m in [regex]::Matches($Html, '<img\b[^>]*?\bsrc="(https://[^"\s]+)"', 'Singleline,IgnoreCase')) {
        $u = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value)
        if ($u -notmatch '(?i)\.(?:png|jpe?g|webp|gif|avif)(?:\?[^/]*)?$') { continue }
        if ($urls -notcontains $u) { $urls += $u }
    }
    return $urls
}

function Get-WeebCentralChapterImages {
    param([Parameter(Mandatory)][string]$ChapterId)
    $html = Get-WeebCentralPage -Url "$($script:WC_BASE)/chapters/$ChapterId/images?is_prev=False&current_page=1&reading_style=long_strip"
    return @(ConvertFrom-WeebCentralImages $html)
}

# --- File names ---------------------------------------------------------------

# "319" -> "319", "1" -> "001", "10.5" -> "010.5": integer part to 3 digits, decimals kept.
function Format-MangaChapterNumber {
    param([string]$Text)
    $parts = $Text -split '\.', 2
    $s = '{0:D3}' -f [int]$parts[0]
    if ($parts.Count -gt 1) { $s += '.' + $parts[1] }
    return $s
}

# The .cbz a chapter is saved as. Numbered: <Dir>\<Series> Ch.<NNN>.cbz; specials go to
# <Dir>\Specials\<Series> - <label>.cbz.
function Get-MangaChapterPath {
    param([string]$Dir, [string]$Series, $Chapter)
    if (-not $Chapter.IsSpecial) {
        return (Join-DlPath $Dir "$Series Ch.$(Format-MangaChapterNumber $Chapter.NumberText).cbz")
    }
    $label = ($Chapter.Label -replace '[<>:"/\\|?*]', '' -replace '\s+', ' ').Trim(' ', '.')
    if (-not $label) { $label = $Chapter.Id }
    return (Join-DlPath $Dir 'Specials' "$Series - $label.cbz")
}

# --- ComicInfo.xml and the CBZ ------------------------------------------------

function ConvertTo-MangaXmlText {
    param([string]$Text)
    if (-not $Text) { return '' }
    $clean = $Text -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', ''
    return [System.Security.SecurityElement]::Escape($clean)
}

# ComicInfo 2.0, elements in the schema's order. Manga is YesAndRightToLeft only on the
# Manga shelf: manhwa and webtoons read top to bottom.
function New-MangaComicInfo {
    param($Series, $Chapter, [string]$Shelf, [int]$PageCount)
    $e = { param($n, $v) if ($v) { "  <$n>$(ConvertTo-MangaXmlText ([string]$v))</$n>" } }
    $lines = @(
        '<?xml version="1.0" encoding="utf-8"?>'
        '<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">'
        (& $e 'Title' $Chapter.Label)
        (& $e 'Series' $Series.Title)
        $(if (-not $Chapter.IsSpecial) { & $e 'Number' $Chapter.NumberText })
        (& $e 'Summary' $Series.Description)
        (& $e 'Year' $Series.Year)
        (& $e 'Writer' (@($Series.Authors) -join ', '))
        (& $e 'Genre' (@($Series.Tags) -join ', '))
        (& $e 'Web' $Series.Url)
        "  <PageCount>$PageCount</PageCount>"
        '  <LanguageISO>en</LanguageISO>'
        "  <Manga>$(if ($Shelf -eq 'Manga') { 'YesAndRightToLeft' } else { 'No' })</Manga>"
        '</ComicInfo>'
    )
    return (($lines | Where-Object { $_ }) -join "`n") + "`n"
}

# Write ComicInfo.xml, then the pages, into <Path>.part and move it to <Path>. Pages are
# @{ Name; Bytes } records already in memory; nothing else touches the disk.
function Write-MangaCbz {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$ComicInfo, [Parameter(Mandatory)][object[]]$Pages)
    Add-Type -AssemblyName System.IO.Compression
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $part = "$Path.part"
    $level = [System.IO.Compression.CompressionLevel]::NoCompression
    $fs = $null; $zip = $null
    try {
        $fs = [System.IO.File]::Open($part, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
        $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create, $false)
        $entries = @([PSCustomObject]@{ Name = 'ComicInfo.xml'; Bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($ComicInfo) }) + @($Pages)
        foreach ($p in $entries) {
            $s = $zip.CreateEntry($p.Name, $level).Open()
            try { $s.Write($p.Bytes, 0, $p.Bytes.Length) } finally { $s.Dispose() }
        }
        $zip.Dispose(); $zip = $null
        $fs.Dispose();  $fs = $null
        Move-Item -LiteralPath $part -Destination $Path -Force
    } catch {
        if ($zip) { $zip.Dispose() }
        if ($fs)  { $fs.Dispose() }
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        throw
    }
}

# --- Worker -------------------------------------------------------------------

# Download one chapter into memory and write its .cbz. Returns the bytes written, or $null
# when any page could not be fetched (then nothing is written).
function Save-MangaChapter {
    param($Job, $Chapter, [string]$Path)
    $urls = @(Get-WeebCentralChapterImages -ChapterId $Chapter.id)
    if ($urls.Count -eq 0) { Write-Log "No page images for $($Chapter.label)" 'WARN'; return $null }
    $pages = @(); $i = 0
    foreach ($u in $urls) {
        $i++
        $bytes = Get-MangaImageBytes -Url $u
        if (-not $bytes -or $bytes.Length -eq 0) { Write-Log "Page $i of $($Chapter.label) failed: $u" 'WARN'; return $null }
        $ext = [regex]::Match($u, '(?i)\.(png|jpe?g|webp|gif|avif)(?:\?|$)').Groups[1].Value.ToLowerInvariant()
        if (-not $ext) { $ext = 'jpg' }
        $pages += [PSCustomObject]@{ Name = ('{0:D3}.{1}' -f $i, $ext); Bytes = $bytes }
    }
    $ch = [PSCustomObject]@{ Id = $Chapter.id; Label = $Chapter.label; NumberText = $Chapter.number; IsSpecial = [bool]$Chapter.special }
    $info = New-MangaComicInfo -Series $Job.series -Chapter $ch -Shelf $Job.shelf -PageCount $pages.Count
    Write-MangaCbz -Path $Path -ComicInfo $info -Pages $pages
    return [long]((Get-Item -LiteralPath $Path).Length)
}

# The background worker: resumable (a chapter whose .cbz exists is skipped), one chapter in
# memory at a time, progress flushed to the job file after each.
function Invoke-DlmangaWorker {
    param([Parameter(Mandatory)][PSCustomObject]$Job)
    $Job.pid = $PID
    $Job.startedAt = (Get-DlmangaUtcStamp)
    $Job.done = 0; $Job.saved = 0; $Job.failed = @(); $Job.doneBytes = 0
    Update-DlmangaJob -Job $Job -Status $script:DLMANGA_JOB_RUNNING -Current '' -Message 'downloading'
    Write-Log "Worker started: $($Job.title) ($($Job.total) chapters)" 'INFO'

    $first = $true
    foreach ($ch in @($Job.chapters)) {
        $path = Get-MangaChapterPath -Dir $Job.destination -Series $Job.seriesName -Chapter ([PSCustomObject]@{
            Id = $ch.id; Label = $ch.label; NumberText = $ch.number; IsSpecial = [bool]$ch.special })
        if (Test-Path -LiteralPath $path) {
            $Job.done++
            Write-Log "Skipping $($ch.label): already saved" 'DEBUG'
            Update-DlmangaJob -Job $Job -Current $ch.label
            continue
        }
        if (-not $first -and [int]$Job.delayMs -gt 0) { Start-Sleep -Milliseconds ([int]$Job.delayMs) }
        $first = $false

        Update-DlmangaJob -Job $Job -Current $ch.label
        $size = $null
        try { $size = Save-MangaChapter -Job $Job -Chapter $ch -Path $path }
        catch { Write-Log "Chapter $($ch.label) failed: $($_.Exception.Message)" 'WARN' }

        if ($null -ne $size) {
            $Job.done++; $Job.saved++; $Job.doneBytes += $size
            Write-Log "Saved $($ch.label) ($(Format-DlmangaSize $size))" 'SUCCESS'
        } else {
            $Job.failed = @($Job.failed) + @($ch.label)
        }
        Update-DlmangaJob -Job $Job
    }
    Complete-DlmangaJob -Job $Job -Message "$($Job.saved) saved, $(@($Job.failed).Count) failed, $($Job.done - $Job.saved) already present"
    Write-Log "Worker finished: $($Job.status)" 'INFO'
}

# --- Decisions (pure) ---------------------------------------------------------

# --shelf wins; else Weeb Central Type Manga -> Manga, Manhwa -> Manhwa, any other type (Manhua, OEL)
# -> Webtoons; no match -> Manga.
function Get-MangaShelf {
    param([string]$Override, $Series)
    if ($Override) { return $(switch ($Override) { 'webtoons' { 'Webtoons' } 'manhwa' { 'Manhwa' } default { 'Manga' } }) }
    if (-not $Series) { return 'Manga' }
    return $(switch ($Series.Type) { 'Manga' { 'Manga' } 'Manhwa' { 'Manhwa' } default { 'Webtoons' } })
}

# chapters | torrent | none | need-weebcentral | need-nyaa. HasNyaa means a usable torrent
# pick exists (for auto mode that pick already met minSeeds).
function Get-MangaMode {
    param([switch]$ForceChapters, [switch]$ForceVolumes, [string]$Shelf, [bool]$HasWeebCentral, [bool]$HasNyaa)
    if ($ForceChapters) { return $(if ($HasWeebCentral) { 'chapters' } else { 'need-weebcentral' }) }
    if ($ForceVolumes)  { return $(if ($HasNyaa) { 'torrent' } else { 'need-nyaa' }) }
    if ($Shelf -ne 'Manga' -and $HasWeebCentral) { return 'chapters' }
    if ($HasNyaa) { return 'torrent' }
    if ($HasWeebCentral) { return 'chapters' }
    return 'none'
}
