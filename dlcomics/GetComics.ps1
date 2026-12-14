# GetComics client and the file worker for dlcomics: search, post pages, series-name matching,
# the download chain (dls redirect -> direct file or pixeldrain), resumable streaming, zip
# unpacking, and the background worker loop.
#
# Every network call goes through Get-GetComicsPage (text), Resolve-GetComicsRedirect (one
# request, no redirect follow), Get-ComicRemoteSize and Open-ComicDownload (file bytes), so the
# tests mock those and read fixtures from dlcomics/tests/fixtures/.
#
# Needs lib/Platform.ps1 (Join-DlPath) and Write-Log; the worker also needs Jobs.ps1.

$script:GC_BASE = 'https://getcomics.org'

# One desktop browser User-Agent for every request this tool makes.
$script:COMIC_USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'

$script:COMIC_EXTENSIONS = @('.cbz', '.cbr', '.cb7', '.pdf')
$script:COMIC_IMAGE_EXTENSIONS = @('.jpg', '.jpeg', '.png', '.webp', '.gif')

# --- Text helpers -------------------------------------------------------------

# Lowercase, punctuation stripped, whitespace collapsed: the form titles are compared in.
function ConvertTo-ComicKey {
    param([string]$Text)
    if (-not $Text) { return '' }
    $t = [System.Net.WebUtility]::HtmlDecode($Text).ToLowerInvariant()
    return (($t -replace '[^a-z0-9]+', ' ').Trim())
}

# Decode entities and turn en/em dashes into " - ", the way series names are compared.
function Format-ComicTitle {
    param([string]$Html)
    if (-not $Html) { return '' }
    $t = [System.Net.WebUtility]::HtmlDecode(([regex]::Replace($Html, '<[^>]*>', ' ')))
    $t = [regex]::Replace($t, '\s*[\u2013\u2014]\s*', ' - ')
    return ([regex]::Replace($t, '\s+', ' ')).Trim()
}

# "Batman - Hush #23 - 29 (2024)" -> "Batman - Hush".
function Get-ComicSeriesName {
    param([string]$Title)
    $t = $Title
    $m = [regex]::Match($t, '#|\sVol[. ]|\sBook\s+\d|\s\(', 'IgnoreCase')
    if ($m.Success) { $t = $t.Substring(0, $m.Index) }
    return (($t.Trim() -replace '\s*-\s*$', '').Trim())
}

# Folder-safe series name: ":" becomes " -", other invalid characters are dropped.
function ConvertTo-ComicFolderName {
    param([string]$Text)
    if (-not $Text) { return $null }
    $t = $Text -replace '\s*:\s*', ' - '
    $t = ($t -replace '[<>"/\\|?*]', '') -replace '\s+', ' '
    $t = $t.Trim().TrimEnd('.', ' ')
    if (-not $t) { return $null }
    return $t
}

function ConvertTo-ComicFileName {
    param([string]$Name)
    $n = [System.IO.Path]::GetFileName(($Name -replace '\\', '/'))
    $n = ($n -replace '[<>:"/\\|?*\x00-\x1F]', '-').Trim().TrimEnd('.', ' ')
    if (-not $n) { throw "empty file name" }
    return $n
}

# "242 MB" / "2.4 GB" -> bytes; 0 when it does not parse.
function ConvertTo-ComicBytes {
    param([string]$Text)
    $m = [regex]::Match($Text, '(\d+(?:\.\d+)?)\s*(KB|MB|GB|TB)\b', 'IgnoreCase')
    if (-not $m.Success) { return [long]0 }
    $mult = switch ($m.Groups[2].Value.ToUpperInvariant()) { 'KB' { 1KB } 'MB' { 1MB } 'GB' { 1GB } default { 1TB } }
    return [long]([double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture) * $mult)
}

# --- HTTP seam ----------------------------------------------------------------

function Get-GetComicsPage {
    param([Parameter(Mandatory)][string]$Url)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -UserAgent $script:COMIC_USER_AGENT -TimeoutSec 30
    # The body may carry no charset, so .Content would be read as Latin-1 on Windows PowerShell.
    return [System.Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
}

# GET without following redirects; the Location of a 3xx, or $null when there is none.
function Resolve-GetComicsRedirect {
    param([Parameter(Mandatory)][string]$Url)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $req = [Net.HttpWebRequest]::Create($Url)
    $req.UserAgent = $script:COMIC_USER_AGENT
    $req.AllowAutoRedirect = $false
    $req.Timeout = 30000
    $resp = $req.GetResponse()
    try {
        $loc = $resp.Headers['Location']
        if (-not $loc -or [int]$resp.StatusCode -lt 300 -or [int]$resp.StatusCode -ge 400) { return $null }
        if ($loc -notmatch '^https?://') { $loc = (New-Object Uri((New-Object Uri $Url), $loc)).AbsoluteUri }
        return $loc
    } finally { $resp.Close() }
}

# Open a file for streaming. -Offset starts at that byte (Range), -To ends at that byte.
# Total is the whole file's size (Content-Range, else Content-Length). The caller closes
# Stream and Response.
function Open-ComicDownload {
    param([Parameter(Mandatory)][string]$Url, [long]$Offset = 0, [long]$To = -1)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $req = [Net.HttpWebRequest]::Create($Url)
    $req.UserAgent = $script:COMIC_USER_AGENT
    $req.Timeout = 30000
    $req.ReadWriteTimeout = 60000
    if ($To -ge 0)         { $req.AddRange($Offset, $To) }
    elseif ($Offset -gt 0) { $req.AddRange($Offset) }
    $resp = $req.GetResponse()
    $total = [long]$resp.ContentLength
    $cr = [regex]::Match([string]$resp.Headers['Content-Range'], '/(\d+)\s*$')
    if ($cr.Success) { $total = [long]$cr.Groups[1].Value }
    return [PSCustomObject]@{ Status = [int]$resp.StatusCode; Total = $total; Stream = $resp.GetResponseStream(); Response = $resp }
}

# File size from a one-byte Range request; 0 when the server does not say.
function Get-ComicRemoteSize {
    param([Parameter(Mandatory)][string]$Url)
    $dl = Open-ComicDownload -Url $Url -Offset 0 -To 0
    try { return [long][Math]::Max(0, $dl.Total) }
    finally { $dl.Stream.Dispose(); if ($dl.Response) { $dl.Response.Close() } }
}

# --- Search -------------------------------------------------------------------

function ConvertFrom-GetComicsSearch {
    param([string]$Html)
    $out = @()
    if (-not $Html) { return $out }
    $rx = '<h1 class="post-title">\s*<a href="([^"]+)"[^>]*>(.*?)</a>'
    foreach ($m in [regex]::Matches($Html, $rx, 'Singleline')) {
        $title = Format-ComicTitle $m.Groups[2].Value
        if (-not $title) { continue }
        $out += [PSCustomObject]@{ Title = $title; Url = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value) }
    }
    return $out
}

# True when the page links the page after $Page.
function Test-GetComicsNextPage {
    param([string]$Html, [int]$Page = 1)
    return [regex]::IsMatch($Html, 'href="[^"]*/page/' + ($Page + 1) + '/')
}

# Up to 3 pages (12 results each, newest first), in page order, duplicates dropped.
function Find-GetComicsResults {
    param([Parameter(Mandatory)][string]$Query, [int]$MaxPages = 3)
    $q = [uri]::EscapeDataString($Query).Replace('%20', '+')
    $out = @(); $seen = @{}
    for ($page = 1; $page -le $MaxPages; $page++) {
        $url = if ($page -eq 1) { "$($script:GC_BASE)/?s=$q" } else { "$($script:GC_BASE)/page/$page/?s=$q" }
        try { $html = Get-GetComicsPage -Url $url }
        catch {
            if ($page -eq 1) { throw }
            Write-Log "GetComics page $page failed: $($_.Exception.Message)" 'WARN'
            break
        }
        foreach ($r in @(ConvertFrom-GetComicsSearch $html)) {
            if ($seen.ContainsKey($r.Url)) { continue }
            $seen[$r.Url] = $true
            $out += $r
        }
        if (-not (Test-GetComicsNextPage -Html $html -Page $page)) { break }
    }
    return $out
}

# --- Matching -----------------------------------------------------------------

# Candidates (every query word in the title), best first: score desc, then search position.
function Select-ComicCandidates {
    param([object[]]$Results, [string]$Query)
    $qKey = ConvertTo-ComicKey $Query
    if (-not $qKey) { return @() }
    $words = @($qKey -split ' ')
    $out = @(); $pos = 0
    foreach ($r in $Results) {
        $pos++
        $k = ' ' + (ConvertTo-ComicKey $r.Title) + ' '
        if (@($words | Where-Object { $k.Contains(" $_ ") }).Count -ne $words.Count) { continue }
        $series = Get-ComicSeriesName $r.Title
        $score = 0
        if ((ConvertTo-ComicKey $series) -eq $qKey) { $score += 100 }
        if ([regex]::IsMatch($r.Title, '\b(Complete|Collection|Omnibus|Compendium|Absolute|Deluxe|TPB|Library Edition)\b', 'IgnoreCase') -or
            [regex]::IsMatch($r.Title, '(#|Vol\.?|Book)\s*\d+\s*-\s*\d+', 'IgnoreCase')) { $score += 50 }
        if ($r.Title -match '(?i)Fan-Made') { $score -= 200 }
        $out += [PSCustomObject]@{ Score = $score; Position = $pos; Title = $r.Title; Url = $r.Url; Series = $series }
    }
    return @($out | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Position'; Descending = $false })
}

# --all: every search result of the pick's series, oldest first (search order is newest first).
function Select-ComicSeriesPosts {
    param([object[]]$Results, [string]$Series)
    $key = ConvertTo-ComicKey $Series
    $same = @($Results | Where-Object { (ConvertTo-ComicKey (Get-ComicSeriesName $_.Title)) -eq $key })
    [array]::Reverse($same)
    return $same
}

# --- Post page ----------------------------------------------------------------

# Title, the Size line and the download items. An item is @{ Label; DlsUrl; SizeBytes }; none
# means the post offers only hosts we do not support.
function ConvertFrom-GetComicsPost {
    param([string]$Html, [string]$Url)
    $h1 = [regex]::Match($Html, '<h1 class="post-title">(.*?)</h1>', 'Singleline')
    $title = Format-ComicTitle $h1.Groups[1].Value
    $sizeM = [regex]::Match($Html, '<strong>\s*Size\s*:\s*</strong>\s*([^<]+)', 'IgnoreCase')
    $sizeText = $sizeM.Groups[1].Value.Trim()
    $items = @()

    $btn = [regex]::Match($Html, '<a\b[^>]*title="DOWNLOAD NOW"[^>]*>')
    $btnHref = [regex]::Match($btn.Value, 'href="(https://getcomics\.org/dls/[^"]+)"')
    if ($btn.Success -and $btnHref.Success) {
        $items += [PSCustomObject]@{ Label = $title; DlsUrl = [System.Net.WebUtility]::HtmlDecode($btnHref.Groups[1].Value); SizeBytes = (ConvertTo-ComicBytes $sizeText) }
    } else {
        foreach ($li in [regex]::Matches($Html, '<li\b[^>]*>(.*?)</li>', 'Singleline')) {
            # PIXELDRAIN first; "Link 1" is the main server (comicfiles.ru) on posts that carry no pixeldrain mirror.
            $pd = $null
            foreach ($mirror in 'PIXELDRAIN', 'Link 1') {
                $pd = [regex]::Match($li.Groups[1].Value, '<a\b[^>]*href="(https://getcomics\.org/dls/[^"]+)"[^>]*>\s*<span[^>]*>\s*' + $mirror + '\s*</span>', 'IgnoreCase')
                if ($pd.Success) { break }
            }
            if (-not $pd.Success) { continue }
            $text = Format-ComicTitle $li.Groups[1].Value
            $label = [regex]::Match($text, '^(.*?)\s+:(?:\s|$)').Groups[1].Value
            if (-not $label) { $label = $text }
            $items += [PSCustomObject]@{
                Label = $label.Trim(); DlsUrl = [System.Net.WebUtility]::HtmlDecode($pd.Groups[1].Value)
                SizeBytes = (ConvertTo-ComicBytes ([regex]::Match($label, '\(([^()]*)\)\s*$').Groups[1].Value)) }
        }
    }
    return [PSCustomObject]@{ Url = $Url; Title = $title; Size = $sizeText; Items = @($items) }
}

function Get-GetComicsPost {
    param([Parameter(Mandatory)][string]$Url)
    return (ConvertFrom-GetComicsPost -Html (Get-GetComicsPage -Url $Url) -Url $Url)
}

# The best candidate (top 3 tried, in order) whose post has a usable download; $null if none.
function Get-ComicPick {
    param([object[]]$Ranked)
    foreach ($c in @($Ranked | Select-Object -First 3)) {
        try { $post = Get-GetComicsPost -Url $c.Url }
        catch { Write-Log "Could not read $($c.Url): $($_.Exception.Message)" 'WARN'; continue }
        if ($post.Items.Count -gt 0) { return [PSCustomObject]@{ Candidate = $c; Post = $post } }
        Write-Log "No direct download on $($c.Url)" 'DEBUG'
    }
    return $null
}

# --- Resolving one item -------------------------------------------------------

# dls URL -> @{ Url; FileName; Size } for the file itself (pixeldrain through its info API).
function Resolve-ComicDownload {
    param([Parameter(Mandatory)][string]$DlsUrl)
    $loc = Resolve-GetComicsRedirect -Url $DlsUrl
    if (-not $loc) { throw "the download link did not redirect" }
    $pd = [regex]::Match($loc, '^https?://(?:www\.)?pixeldrain\.com/u/([A-Za-z0-9]+)')
    if ($pd.Success) {
        $id = $pd.Groups[1].Value
        $info = (Get-GetComicsPage -Url "https://pixeldrain.com/api/file/$id/info") | ConvertFrom-Json
        return [PSCustomObject]@{ Url = "https://pixeldrain.com/api/file/${id}?download"; FileName = (ConvertTo-ComicFileName $info.name); Size = [long]$info.size }
    }
    $leaf = ($loc -replace '[?#].*$', '').Split('/')[-1]
    return [PSCustomObject]@{ Url = $loc; FileName = (ConvertTo-ComicFileName ([uri]::UnescapeDataString($leaf))); Size = (Get-ComicRemoteSize -Url $loc) }
}

# --- Streaming download -------------------------------------------------------

# append: the server honoured the Range; restart: it sent the whole file (200) instead.
function Get-ComicResumeMode {
    param([long]$Offset, [int]$Status)
    if ($Offset -le 0) { return 'fresh' }
    if ($Status -eq 206) { return 'append' }
    return 'restart'
}

# Stream Url into <Path>.part (resuming it), check the size, rename to Path. Returns bytes.
# -OnProgress gets (bytes in the file so far, bytes/sec) about every -ProgressSec seconds.
function Save-ComicFile {
    param(
        [Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Path,
        [long]$Size = 0, [scriptblock]$OnProgress, [int]$Retries = 3, [int]$ProgressSec = 3
    )
    $part = "$Path.part"
    $lastError = ''
    for ($try = 0; $try -le $Retries; $try++) {
        $dl = $null; $fs = $null
        try {
            $have = if (Test-Path -LiteralPath $part) { [long](Get-Item -LiteralPath $part).Length } else { 0L }
            if ($Size -gt 0 -and $have -gt $Size) { Remove-Item -LiteralPath $part -Force; $have = 0L }
            if ($Size -le 0 -or $have -lt $Size) {
                $dl = Open-ComicDownload -Url $Url -Offset $have
                $mode = Get-ComicResumeMode -Offset $have -Status $dl.Status
                $fs = [System.IO.File]::Open($part, $(if ($mode -eq 'append') { [System.IO.FileMode]::Append } else { [System.IO.FileMode]::Create }), [System.IO.FileAccess]::Write)
                $bytes = if ($mode -eq 'append') { $have } else { 0L }
                $buf = New-Object byte[] (1MB)
                $clock = [System.Diagnostics.Stopwatch]::StartNew()
                $mark = $bytes; $markMs = 0
                while (($n = $dl.Stream.Read($buf, 0, $buf.Length)) -gt 0) {
                    $fs.Write($buf, 0, $n)
                    $bytes += $n
                    if ($OnProgress -and ($clock.ElapsedMilliseconds - $markMs) -ge ($ProgressSec * 1000)) {
                        & $OnProgress $bytes ([long](($bytes - $mark) * 1000 / [Math]::Max(1, $clock.ElapsedMilliseconds - $markMs)))
                        $mark = $bytes; $markMs = $clock.ElapsedMilliseconds
                    }
                }
                $fs.Dispose(); $fs = $null
            }
            $len = [long](Get-Item -LiteralPath $part).Length
            if ($Size -gt 0 -and $len -ne $Size) { throw "connection dropped at $len of $Size bytes" }
            Move-Item -LiteralPath $part -Destination $Path -Force
            return $len
        } catch {
            $lastError = $_.Exception.Message
            if ($try -lt $Retries) {
                Write-Log "Download interrupted (try $($try + 1)): $lastError" 'WARN'
                Start-Sleep -Seconds (2 * ($try + 1))
            }
        } finally {
            if ($fs) { $fs.Dispose() }
            if ($dl) { $dl.Stream.Dispose(); if ($dl.Response) { $dl.Response.Close() } }
        }
    }
    throw "download failed after $($Retries + 1) tries: $lastError"
}

# --- Zip handling -------------------------------------------------------------

# Comic entries go flat into the zip's folder and the zip is deleted; an image-only zip is
# renamed .cbz. Returns @{ Action = extracted|renamed|kept; Extracted; Skipped }.
# shortcut: entries sharing a file name in different folders collide (the second is skipped
# when the sizes match), upgrade if a pack ever ships duplicate names.
function Expand-ComicZip {
    param([Parameter(Mandatory)][string]$ZipPath)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $dir = Split-Path -Parent $ZipPath
    $extracted = 0; $skipped = 0; $action = 'kept'
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $real = @($zip.Entries | Where-Object { $_.Name -and $_.Name -notlike '._*' -and $_.FullName -notlike '__MACOSX/*' })
        $comics = @($real | Where-Object { $script:COMIC_EXTENSIONS -contains [System.IO.Path]::GetExtension($_.Name).ToLowerInvariant() })
        $images = @($real | Where-Object { $script:COMIC_IMAGE_EXTENSIONS -contains [System.IO.Path]::GetExtension($_.Name).ToLowerInvariant() })
        foreach ($e in $comics) {
            $target = Join-Path $dir (ConvertTo-ComicFileName $e.Name)
            if ((Test-Path -LiteralPath $target) -and (Get-Item -LiteralPath $target).Length -eq $e.Length) { $skipped++; continue }
            $in = $e.Open(); $out = $null
            try {
                $out = [System.IO.File]::Create("$target.part")
                $in.CopyTo($out)
                $out.Dispose(); $out = $null
                Move-Item -LiteralPath "$target.part" -Destination $target -Force
                $extracted++
            } finally { if ($out) { $out.Dispose() }; $in.Dispose(); Remove-Item -LiteralPath "$target.part" -Force -ErrorAction SilentlyContinue }
        }
        if ($comics.Count -gt 0) { $action = 'extracted' } elseif ($images.Count -gt 0) { $action = 'renamed' }
    } finally { $zip.Dispose() }
    if ($action -eq 'extracted') { Remove-Item -LiteralPath $ZipPath -Force }
    elseif ($action -eq 'renamed') { Move-Item -LiteralPath $ZipPath -Destination ([System.IO.Path]::ChangeExtension($ZipPath, '.cbz')) -Force }
    return [PSCustomObject]@{ Action = $action; Extracted = $extracted; Skipped = $skipped }
}

# --- Worker -------------------------------------------------------------------

# Download one job item into $Dir and post-process it. Returns the bytes of the saved file.
function Save-ComicItem {
    param($Job, $Item, [string]$Dir)
    $r = Resolve-ComicDownload -DlsUrl $Item.dlsUrl
    $Item.fileName = $r.FileName
    if ($r.Size -gt 0 -and [long]$Item.sizeBytes -ne $r.Size) {
        $Job.totalBytes = [long]$Job.totalBytes + $r.Size - [long]$Item.sizeBytes
        $Item.sizeBytes = $r.Size
    }
    $path = Join-Path $Dir $r.FileName
    if ($r.Size -gt 0 -and (Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -eq $r.Size) {
        Write-Log "Skipping $($r.FileName): already saved" 'DEBUG'
        return [long]$r.Size
    }
    $base = [long]$Job.doneBytes
    # Plain scriptblock (no GetNewClosure): under Pester a closure cannot see the dot-sourced functions.
    $progress = {
        param($bytes, $speed)
        $Job.doneBytes = $base + $bytes
        $Job.speedBps = $speed
        $left = [long]$Job.totalBytes - [long]$Job.doneBytes
        $Job.etaSec = $(if ($speed -gt 0 -and $left -gt 0) { [int]($left / $speed) } else { $null })
        $Job.currentProgress = $(if ($r.Size -gt 0) { [Math]::Round([Math]::Min(1.0, $bytes / $r.Size), 4) } else { 0.0 })
        Update-DlcomicsJob -Job $Job
    }
    $len = Save-ComicFile -Url $r.Url -Path $path -Size $r.Size -OnProgress $progress
    Write-Log "Saved $($r.FileName) ($(Format-DlcomicsSize $len))" 'SUCCESS'

    $ext = [System.IO.Path]::GetExtension($r.FileName).ToLowerInvariant()
    if ($ext -eq '.zip') {
        $z = Expand-ComicZip -ZipPath $path
        switch ($z.Action) {
            'extracted' { Write-Log "Extracted $($z.Extracted) files from $($r.FileName)$(if ($z.Skipped) { " ($($z.Skipped) already present)" })" 'INFO' }
            'renamed'   { Write-Log "$($r.FileName) holds only images: renamed to .cbz" 'INFO' }
            default     { Write-Log "$($r.FileName) holds no comic files: kept as downloaded" 'WARN' }
        }
    } elseif ($ext -in '.rar', '.7z') {
        # shortcut: packs are kept as downloaded (no rar/7z reader built in), upgrade when a post ships one Kavita cannot read.
        Write-Log "$($r.FileName) is a $ext pack: kept as downloaded, unpack it by hand" 'WARN'
    }
    return $len
}

# The background worker: resumable (done items are skipped, a .part continues), one file
# streaming at a time, progress flushed to the job file.
function Invoke-DlcomicsWorker {
    param([Parameter(Mandatory)][PSCustomObject]$Job)
    $Job.pid = $PID
    $Job.startedAt = (Get-DlcomicsUtcStamp)
    $Job.failed = @()
    $Job.totalBytes = [long](@($Job.items | ForEach-Object { [long]$_.sizeBytes } | Measure-Object -Sum).Sum)
    $Job.doneBytes = [long](@($Job.items | Where-Object { $_.status -eq 'done' } | ForEach-Object { [long]$_.sizeBytes } | Measure-Object -Sum).Sum)
    $Job.done = @($Job.items | Where-Object { $_.status -eq 'done' }).Count
    Update-DlcomicsJob -Job $Job -Status $script:DLCOMICS_JOB_RUNNING -Current '' -Message 'downloading'
    Write-Log "Worker started: $($Job.title) ($($Job.total) files)" 'INFO'
    if (-not (Test-Path -LiteralPath $Job.destination)) { New-Item -ItemType Directory -Path $Job.destination -Force | Out-Null }

    foreach ($item in @($Job.items)) {
        if ($item.status -eq 'done') { continue }
        Update-DlcomicsJob -Job $Job -Current $item.label
        # The progress callback moves doneBytes while streaming; settle it from the value before this item.
        $before = [long]$Job.doneBytes
        try {
            $len = Save-ComicItem -Job $Job -Item $item -Dir $Job.destination
            $item.status = 'done'
            $Job.done++
            $Job.doneBytes = $before + $len
        } catch {
            $item.status = 'failed'
            $item.error = $_.Exception.Message
            $Job.failed = @($Job.failed) + @($item.label)
            Write-Log "$($item.label) failed: $($_.Exception.Message)" 'WARN'
        }
        $Job.speedBps = 0; $Job.etaSec = $null; $Job.currentProgress = 0.0
        Update-DlcomicsJob -Job $Job
    }
    Complete-DlcomicsJob -Job $Job
    if ($Job.status -eq $script:DLCOMICS_JOB_COMPLETED) { Write-Log "Worker finished: completed" 'INFO' }
    else { Write-Log "Worker finished: failed ($($Job.message))" 'ERROR' }
}
