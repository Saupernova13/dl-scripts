# YIFY Subtitles (yts-subs.com) client for dlsubs: the second source, for films the open
# OpenSubtitles API lacks. The film page lists subtitles by IMDb id; each downloads as a
# zip holding one .srt.

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

$script:DlYifySite = 'https://yts-subs.com'
$script:DlYifyDownload = 'https://subtitles.yts-subs.com/subtitles'

# Candidates for one film in the wanted language, best release match first. A missing film
# (HTTP 404) gives none; other site or network failures throw.
function Get-DlYifyCandidates {
    param([Parameter(Mandatory)][string]$ImdbId, [Parameter(Mandatory)][string]$VideoName, [string]$Language = 'eng')
    # shortcut: bibliographic codes (ger, fre, ...) are not mapped to names; map them when someone needs another language.
    $culture = [Globalization.CultureInfo]::GetCultures('NeutralCultures') |
        Where-Object { $_.ThreeLetterISOLanguageName -eq $Language } | Select-Object -First 1
    if (-not $culture) { return @() }
    $imdb = ($ImdbId -replace '^tt', '').TrimStart('0').PadLeft(7, '0')
    Wait-DlSubsRateLimit
    try {
        $page = Invoke-WebRequest -Uri "$script:DlYifySite/movie-imdb/tt$imdb" -UserAgent 'Mozilla/5.0' -TimeoutSec 30 -UseBasicParsing
    } catch [Net.WebException] {
        if ($_.Exception.Message -match '\b404\b') { return @() }
        throw
    }
    $mine = Get-DlReleaseTokens $VideoName
    $ranked = foreach ($row in [regex]::Matches([string]$page.Content, '(?s)<tr\b[^>]*data-id=.*?</tr>')) {
        $h = $row.Value
        if ($h -notmatch '(?s)class="sub-lang">\s*([^<]+?)\s*</span>' -or $Matches[1] -ne $culture.EnglishName) { continue }
        if ($h -notmatch '/subtitles/([A-Za-z0-9._-]+)"') { continue }
        $slug = $Matches[1]
        $rating = if ($h -match '(?s)class="label[^"]*">\s*(-?\d+)\s*<') { [int]$Matches[1] } else { 0 }
        $anchor = [regex]::Match($h, '(?s)<a href="/subtitles/[^"]*">(.*?)</a>').Groups[1].Value
        $names = @(($anchor -replace '(?s)<span.*?</span>', '') -split '<br\s*/?>' |
            ForEach-Object { [Net.WebUtility]::HtmlDecode($_).Trim() } | Where-Object { $_ })
        $bestName = $slug; $bestShared = 0
        foreach ($n in $names) {
            $theirs = Get-DlReleaseTokens $n
            $shared = @($mine | Where-Object { $theirs -contains $_ }).Count
            if ($shared -gt $bestShared -or $bestName -eq $slug) { $bestShared = $shared; $bestName = $n }
        }
        [pscustomobject]@{
            Id      = $slug
            Name    = $bestName
            Url     = "$script:DlYifyDownload/$slug.zip"
            ImdbId  = $imdb.TrimStart('0')
            Hash    = $false
            HI      = $false
            LastCue = 0
            Score   = [math]::Round([math]::Min($bestShared, 6) + [math]::Log10([math]::Max($rating, 0) + 1), 2)
            Source  = 'yify'
        }
    }
    @($ranked | Sort-Object Score -Descending)
}

# Downloads one YIFY subtitle zip and returns the text of its largest .srt.
function Get-DlYifySubtitleText {
    param([Parameter(Mandatory)][object]$Candidate)
    Wait-DlSubsRateLimit
    $tmp = [IO.Path]::GetTempFileName()
    try {
        Invoke-WebRequest -Uri $Candidate.Url -UserAgent 'Mozilla/5.0' -OutFile $tmp -TimeoutSec 60 -UseBasicParsing
        $bytes = [IO.File]::ReadAllBytes($tmp)
    } finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    if ($bytes.Length -lt 2 -or $bytes[0] -ne 0x50 -or $bytes[1] -ne 0x4B) { throw 'YIFY Subtitles returned no subtitle archive' }
    $zip = New-Object IO.Compression.ZipArchive((New-Object IO.MemoryStream(, $bytes)))
    try {
        $entry = $zip.Entries | Where-Object { $_.FullName -match '\.srt$' } | Sort-Object Length -Descending | Select-Object -First 1
        if (-not $entry) { throw 'YIFY Subtitles returned no subtitle archive' }
        $s = $entry.Open()
        $out = New-Object IO.MemoryStream
        try { $s.CopyTo($out) } finally { $s.Dispose() }
        return ConvertFrom-DlSubtitleBytes $out.ToArray()
    } finally { $zip.Dispose() }
}
