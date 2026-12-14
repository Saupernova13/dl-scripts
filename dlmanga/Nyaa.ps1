# nyaa.si client for dlmanga's volume mode: search the English-translated literature
# category, drop novels and audiobooks, check the file list of the best few, pick one.
#
# The only network call is Get-NyaaPage, which the tests mock. Needs WeebCentral.ps1 loaded
# first (ConvertTo-MangaKey, the User-Agent) and Write-Log.

$script:NYAA_BASE = 'https://nyaa.si'

# Titles that name something other than manga volumes.
$script:NYAA_REJECT_TITLE = '(?i)\b(?:light\s*novels?|novels?|audio\s*books?|LN|epub)\b'
$script:NYAA_COMIC_EXT = @('cbz', 'cbr', 'zip', '7z', 'rar', 'jpg', 'jpeg', 'png', 'webp')
$script:NYAA_OTHER_EXT = @('epub', 'mobi', 'azw3', 'pdf', 'mp3', 'm4b')

function Get-NyaaPage {
    param([Parameter(Mandatory)][string]$Url)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -UserAgent $script:MANGA_USER_AGENT -TimeoutSec 30
    return [System.Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
}

# Rows of a search page. Cells with class text-center hold, in order: size, date, seeders,
# leechers, downloads (the first text-center cell with links is the magnet one and has no text).
function ConvertFrom-NyaaSearch {
    param([string]$Html)
    $out = @()
    if (-not $Html) { return $out }
    foreach ($row in [regex]::Matches($Html, '<tr\s+class="(?:success|default|danger)"[^>]*>(.*?)</tr>', 'Singleline')) {
        $r = $row.Groups[1].Value
        $id    = [regex]::Match($r, 'href="/view/(\d+)"')
        $title = [regex]::Match($r, 'href="/view/\d+" title="([^"]*)"')
        $mag   = [regex]::Match($r, 'href="(magnet:\?[^"]+)"')
        $cells = [regex]::Matches($r, '<td class="text-center"[^>]*>\s*([^<]+?)\s*</td>')
        if (-not $id.Success -or -not $title.Success -or -not $mag.Success -or $cells.Count -lt 5) { continue }
        $num = { param($s) if ($s -match '^\d+$') { [int]$s } else { 0 } }
        $out += [PSCustomObject]@{
            Id       = $id.Groups[1].Value
            Title    = [System.Net.WebUtility]::HtmlDecode($title.Groups[1].Value)
            Magnet   = [System.Net.WebUtility]::HtmlDecode($mag.Groups[1].Value)
            Size     = $cells[0].Groups[1].Value
            Seeders  = (& $num $cells[2].Groups[1].Value)
            Leechers = (& $num $cells[3].Groups[1].Value)
        }
    }
    return $out
}

# Every query word in the title, and nothing that says novel, audiobook or epub.
function Test-NyaaTitleRelevant {
    param([string]$Title, [string]$Query)
    if ($Title -match $script:NYAA_REJECT_TITLE) { return $false }
    $k = ' ' + (ConvertTo-MangaKey $Title) + ' '
    $words = @((ConvertTo-MangaKey $Query) -split ' ' | Where-Object { $_ })
    if ($words.Count -eq 0) { return $false }
    return (@($words | Where-Object { $k.Contains(" $_ ") }).Count -eq $words.Count)
}

# Seeders, +1000 for a volume-range pack or a complete/omnibus set, +200 for a digital release.
function Get-NyaaScore {
    param([string]$Title, [int]$Seeders)
    $score = $Seeders
    $vol = '(?:v(?:ol(?:ume)?s?)?[\s.]*)'
    if ($Title -match "(?i)\b${vol}\d+\s*-\s*${vol}?\d+" -or $Title -match '(?i)\b(?:Complete|Omnibus)\b') { $score += 1000 }
    if ($Title -match '(?i)\(Digital\)') { $score += 200 }
    return $score
}

# File names listed on a /view/<id> page.
function ConvertFrom-NyaaFileList {
    param([string]$Html)
    $names = @()
    foreach ($m in [regex]::Matches($Html, '<li><i class="fa fa-file"></i>(.*?)\s*<span class="file-size">', 'Singleline')) {
        $names += [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value).Trim()
    }
    return $names
}

# Mostly comic content, and not mostly ebooks or audio.
function Test-NyaaComicFiles {
    param([string[]]$Files)
    $files = @($Files)
    if ($files.Count -eq 0) { return $false }
    $ext = { param($f) [System.IO.Path]::GetExtension($f).TrimStart('.').ToLowerInvariant() }
    $comic = @($files | Where-Object { (& $ext $_) -in $script:NYAA_COMIC_EXT }).Count
    $other = @($files | Where-Object { (& $ext $_) -in $script:NYAA_OTHER_EXT }).Count
    return ($comic * 2 -ge $files.Count -and $other * 2 -lt $files.Count)
}

# Relevant rows, best score first; the top $VerifyTop get their file list checked. Verified is
# $true / $false, or $null when the row was not checked (or the page could not be read).
function Get-NyaaCandidates {
    param([Parameter(Mandatory)][string]$Query, [int]$VerifyTop = 3)
    $q = [uri]::EscapeDataString($Query)
    $html = Get-NyaaPage -Url "$($script:NYAA_BASE)/?f=0&c=3_1&q=$q&s=seeders&o=desc"
    $rows = @(ConvertFrom-NyaaSearch $html | Where-Object { Test-NyaaTitleRelevant -Title $_.Title -Query $Query } |
        ForEach-Object {
            $_ | Add-Member -NotePropertyName Score -NotePropertyValue (Get-NyaaScore -Title $_.Title -Seeders $_.Seeders) -PassThru |
                 Add-Member -NotePropertyName Verified -NotePropertyValue $null -PassThru
        } | Sort-Object -Property Score -Descending)
    foreach ($row in @($rows | Select-Object -First $VerifyTop)) {
        try {
            $files = @(ConvertFrom-NyaaFileList (Get-NyaaPage -Url "$($script:NYAA_BASE)/view/$($row.Id)"))
            $row.Verified = (Test-NyaaComicFiles $files)
        } catch {
            Write-Log "Could not read the file list of nyaa $($row.Id): $($_.Exception.Message)" 'DEBUG'
        }
    }
    return $rows
}

# The first verified candidate with enough seeders, or $null.
function Select-NyaaPick {
    param([object[]]$Candidates, [int]$MinSeeds = 1)
    foreach ($c in $Candidates) { if ($c.Verified -eq $true -and $c.Seeders -ge $MinSeeds) { return $c } }
    return $null
}

# POST the magnet to qBittorrent (plain API, no login) saving into $SavePath.
function Add-MangaTorrent {
    param([string]$QbitHost, [string]$Magnet, [string]$SavePath)
    $r = Invoke-WebRequest -Uri "$($QbitHost.TrimEnd('/'))/api/v2/torrents/add" -Method POST -UseBasicParsing `
            -Body @{ urls = $Magnet; savepath = $SavePath } -TimeoutSec 30
    return ($r.StatusCode -eq 200)
}
