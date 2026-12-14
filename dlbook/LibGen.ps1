# LibGen.ps1
# Library Genesis client for dlbook: search URL, result-page parsing, ranking, filing paths and
# the download. Everything is a pure function except Invoke-LibGenSearch and Save-LibGenBook,
# which are the only network and disk touchers. Needs lib/DriveResolver.ps1 (Write-Log,
# Join-DlPath, Test-DlWindows) and lib/MediaFolders.ps1 (ConvertTo-DlFolderName).

$script:LIBGEN_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
$script:LIBGEN_STOPWORDS = @('a', 'an', 'the', 'and', 'of')

function Get-LibGenSearchUrl {
    param([string]$Mirror, [string]$Query)
    $q = [uri]::EscapeDataString($Query)
    return ($Mirror.TrimEnd('/') + "/index.php?req=$q&topics%5B%5D=l&topics%5B%5D=f&res=100&filesuns=all")
}

function ConvertFrom-LibGenSearch {
    param([string]$Html)
    $books = @()
    if ($Html -notmatch 'id="tablelibgen"') { return $books }
    foreach ($row in [regex]::Matches($Html, '(?s)<tr>\s*<td.*?</tr>')) {
        $tds = @([regex]::Matches($row.Value, '(?s)<td[^>]*>(.*?)</td>') | ForEach-Object { $_.Groups[1].Value })
        if ($tds.Count -lt 9) { continue }
        $md5 = [regex]::Match($tds[8], '/ads\.php\?md5=([0-9a-fA-F]{32})')
        $col = [regex]::Match($tds[0], 'badge-secondary"+>\s*([a-z])\b')
        $ti  = [regex]::Match($tds[0], '(?s)href="edition\.php\?id=\d+">(.*?)</a>')
        if (-not ($md5.Success -and $col.Success -and $ti.Success)) { continue }
        if ($col.Groups[1].Value -notin 'f', 'l') { continue }

        $text = { param($s) ([regex]::Replace([System.Net.WebUtility]::HtmlDecode(([regex]::Replace($s, '(?s)<[^>]*>', ' '))), '\s+', ' ')).Trim() }
        $title  = & $text ([regex]::Replace($ti.Groups[1].Value, '(?s)<i>.*?</i>', ''))
        $series = & $text ([regex]::Match($tds[0], '(?s)^\s*<b>(.*?)</b>').Groups[1].Value)
        $year   = 0
        [int]::TryParse((& $text $tds[3]), [ref]$year) | Out-Null
        $c = $col.Groups[1].Value
        $books += [PSCustomObject]@{
            Md5        = $md5.Groups[1].Value.ToLower()
            Title      = $title
            Series     = $series
            Author     = (& $text $tds[1])
            Publisher  = (& $text $tds[2])
            Year       = $year
            Language   = (& $text $tds[4])
            Size       = (& $text $tds[6])
            Ext        = (& $text $tds[7]).ToLower()
            Collection = $c
            Kind       = $(if ($c -eq 'f') { 'novel' } else { 'textbook' })
        }
    }
    return $books
}

function Get-LibGenDownloadUrl {
    param([string]$Html, [string]$Mirror)
    $m = [regex]::Match($Html, 'href="(get\.php\?md5=[0-9a-fA-F]{32}(?:&|&amp;)key=[^"]+)"')
    if (-not $m.Success) { return $null }
    return ($Mirror.TrimEnd('/') + '/' + $m.Groups[1].Value.Replace('&amp;', '&'))
}

function Get-BookTokens {
    param([string]$Text)
    $t = ($Text.ToLower() -replace '[^\p{L}\p{N}]+', ' ').Trim()
    if (-not $t) { return @() }
    return @($t -split ' ' | Where-Object { $_ -notin $script:LIBGEN_STOPWORDS })
}

function Get-BookMatchScore {
    param([string]$Query, $Book)
    $q = @(Get-BookTokens $Query)
    $title = @(Get-BookTokens $Book.Title)
    $all = @($title) + @(Get-BookTokens $Book.Series) + @(Get-BookTokens $Book.Author)
    $cov = 0.0
    if ($q.Count -gt 0) { $cov = @($q | Where-Object { $_ -in $all }).Count / $q.Count }
    return [PSCustomObject]@{
        Coverage = $cov
        Extra    = @($title | Where-Object { $_ -notin $q }).Count
    }
}

function Select-LibGenBook {
    param(
        $Books, [string]$Query, [string]$Language,
        [string[]]$NovelFormats, [string[]]$TextbookFormats
    )
    $Books = @($Books)
    if ($Language) {
        $lang = @($Books | Where-Object { $_.Language -and $_.Language.ToLower().Contains($Language.ToLower()) })
        if ($lang.Count -gt 0) { $Books = $lang }
    }
    $scored = @($Books | ForEach-Object {
        $s = Get-BookMatchScore -Query $Query -Book $_
        [PSCustomObject]@{ Book = $_; Coverage = $s.Coverage; Extra = $s.Extra }
    })
    if ($scored.Count -eq 0) { return @() }
    $sorted = @($scored | Sort-Object @{Expression = 'Coverage'; Descending = $true}, @{Expression = 'Extra'; Descending = $false})
    $best = $sorted[0]
    if ($best.Coverage -lt 0.5) { return @() }

    # The shelf is a vote of every row that matches the query, not just the best one: LibGen
    # files some novels under non-fiction ("Dune" pdf), and one row should not move a novel.
    $top = @($sorted | Where-Object { $_.Coverage -eq $best.Coverage })
    $fCount = @($top | Where-Object { $_.Book.Collection -eq 'f' }).Count
    $coll = if ($fCount -ge ($top.Count - $fCount)) { 'f' } else { 'l' }
    $kind = if ($coll -eq 'f') { 'novel' } else { 'textbook' }
    $formats = @(if ($coll -eq 'f') { $NovelFormats } else { $TextbookFormats })

    $keep = @($sorted | Where-Object { $formats -contains $_.Book.Ext })
    $out = @($keep | Sort-Object `
        @{Expression = 'Coverage'; Descending = $true}, `
        @{Expression = 'Extra'; Descending = $false}, `
        @{Expression = { [array]::IndexOf($formats, $_.Book.Ext) }; Descending = $false}, `
        @{Expression = { $_.Book.Year }; Descending = $true})
    return @($out | ForEach-Object {
        $_.Book | Add-Member -NotePropertyName Kind -NotePropertyValue $kind -Force -PassThru
    })
}

function Format-BookAuthor {
    param([string]$Author)
    if (-not $Author) { return 'Unknown Author' }
    $a = ($Author -split ';')[0]
    $a = ($a -replace '\([^)]*\)', ' ' -replace '\s+', ' ').Trim()
    $parts = @($a -split ',')
    if ($parts.Count -eq 2 -and $parts[0].Trim() -and $parts[0].Trim() -notmatch '\s' -and $parts[1].Trim()) {
        $a = $parts[1].Trim() + ' ' + $parts[0].Trim()
    } else {
        $a = $parts[0]
    }
    $a = $a.Trim()
    if (-not $a) { return 'Unknown Author' }
    return $a
}

function Get-BookTargetPath {
    param([string]$Root, $Book)
    $shelf = if ($Book.Kind -eq 'novel') { 'Novels' } else { 'Textbooks' }
    $author = ConvertTo-DlFolderName (Format-BookAuthor $Book.Author)
    $title = ConvertTo-DlFolderName $Book.Title
    # Some uploads shout the title (LORD OF THE FLIES); file those in title case.
    if ($title -cnotmatch '[a-z]') { $title = (Get-Culture).TextInfo.ToTitleCase($title.ToLower()) }
    if (-not $title) { $title = $Book.Md5 }
    if ($title.Length -gt 120) { $title = $title.Substring(0, 120).TrimEnd() }
    # Author folders: Kavita ignores files that sit loose in a library root.
    $name = if ($author) { "$title - $author" } else { $title }
    if ($Book.Year -gt 0) { $name = "$name ($($Book.Year))" }
    if (-not $author) { $author = 'Unknown Author' }
    return (Join-DlPath $Root $shelf $author "$name.$($Book.Ext)")
}

function Get-LibGenPage {
    param([string]$Url)
    $r = Invoke-WebRequest -Uri $Url -UserAgent $script:LIBGEN_UA -UseBasicParsing -TimeoutSec 30
    if ($r.StatusCode -ne 200) { throw "HTTP $($r.StatusCode)" }
    return [System.Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
}

# True when a row in -Language matches every query word and its title has no extra words.
function Test-LibGenExactHit {
    param($Books, [string]$Query, [string]$Language)
    foreach ($b in @($Books)) {
        if ($Language -and -not ($b.Language -and $b.Language.ToLower().Contains($Language.ToLower()))) { continue }
        $s = Get-BookMatchScore -Query $Query -Book $b
        if ($s.Coverage -eq 1 -and $s.Extra -eq 0) { return $true }
    }
    return $false
}

# LibGen pages hold 25 rows and rank popular titles poorly: "Dune" itself first shows up on
# page 3 of "Dune Herbert". So when page 1 has no exact hit, read up to -Pages pages from the
# mirror that answered, stopping at an exact hit or an empty page.
function Invoke-LibGenSearch {
    param([string[]]$Mirrors, [string]$Query, [string]$Language, [int]$Pages = 4)
    foreach ($mirror in $Mirrors) {
        try {
            $url = Get-LibGenSearchUrl -Mirror $mirror -Query $Query
            $books = @(ConvertFrom-LibGenSearch (Get-LibGenPage $url))
        } catch {
            Write-Log "Mirror $mirror did not answer: $($_.Exception.Message)" "WARN"
            continue
        }
        $seen = @{}
        foreach ($b in $books) { $seen[$b.Md5] = $true }
        for ($p = 2; $p -le $Pages -and $books.Count -gt 0 -and -not (Test-LibGenExactHit $books $Query $Language); $p++) {
            try { $more = @(ConvertFrom-LibGenSearch (Get-LibGenPage "$url&page=$p")) }
            catch { Write-Log "Page $p from $mirror failed: $($_.Exception.Message)" "DEBUG"; break }
            if ($more.Count -eq 0) { break }
            foreach ($b in $more) { if (-not $seen[$b.Md5]) { $seen[$b.Md5] = $true; $books += $b } }
        }
        return @{ Mirror = $mirror; Books = $books }
    }
    throw "No Library Genesis mirror answered. Update book.mirrors in config.json."
}

function Save-LibGenBook {
    param($Book, [string[]]$Mirrors, [string]$OutFile)
    $curl = if (Test-DlWindows) { 'curl.exe' } else { 'curl' }
    $part = "$OutFile.part"
    foreach ($mirror in $Mirrors) {
        try {
            $url = Get-LibGenDownloadUrl -Html (Get-LibGenPage "$($mirror.TrimEnd('/'))/ads.php?md5=$($Book.Md5)") -Mirror $mirror
            if (-not $url) { throw "no download link on the ads page" }
            Write-Log "Downloading from $mirror" "DEBUG"
            & $curl -s -S -L --fail --retry 3 --retry-delay 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 `
                -A $script:LIBGEN_UA -o $part $url
            if ($LASTEXITCODE -ne 0) { throw "curl exited with $LASTEXITCODE" }
            $hash = (Get-FileHash -Algorithm MD5 -LiteralPath $part).Hash
            if ($hash -ne $Book.Md5.ToUpper()) { throw "MD5 mismatch ($hash)" }
            Move-Item -LiteralPath $part -Destination $OutFile -Force
            return $true
        } catch {
            Write-Log "Download via $mirror failed: $($_.Exception.Message)" "WARN"
            Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        }
    }
    return $false
}
