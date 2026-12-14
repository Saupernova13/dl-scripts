# YIFY Subtitles (yts-subs.com), the second subtitle source, for films the open OpenSubtitles API
# lacks: a film page lists subtitles by IMDb id and each downloads as a zip holding one .srt.

$script:YIFYSUBS_DEFAULT_BASE = 'https://yts-subs.com'
$script:YIFYSUBS_DEFAULT_DOWNLOAD = 'https://subtitles.yts-subs.com/subtitles'
$script:YIFYSUBS_USER_AGENT = 'Mozilla/5.0'
$script:YIFYSUBS_ROW_PATTERN = '(?s)<tr\b[^>]*data-id=.*?</tr>'

function Get-YifySubsLanguageName {
    # The English name of an ISO 639-2/T code (eng -> English), the way the site's language column spells it.
    # shortcut: bibliographic codes (ger, fre, ...) are not mapped; map them when someone needs another language.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Language)

    $culture = [System.Globalization.CultureInfo]::GetCultures([System.Globalization.CultureTypes]::NeutralCultures) |
        Where-Object { $_.ThreeLetterISOLanguageName -eq $Language } | Select-Object -First 1
    if ($culture) {
        return $culture.EnglishName
    }
    return ''
}

function ConvertFrom-YifySubsRow {
    # One table row into a candidate, or nothing when it is another language or has no subtitle link.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Html,
        [Parameter(Mandatory)][string]$LanguageName,
        [Parameter(Mandatory)][string]$ImdbNumber,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$VideoToken,
        [Parameter(Mandatory)][string]$DownloadUrl
    )

    if ($Html -notmatch '(?s)class="sub-lang">\s*([^<]+?)\s*</span>' -or $Matches[1] -ne $LanguageName) { return }
    if ($Html -notmatch '/subtitles/([A-Za-z0-9._-]+)"') { return }
    $slug = $Matches[1]
    $rating = if ($Html -match '(?s)class="label[^"]*">\s*(-?\d+)\s*<') { [int]$Matches[1] } else { 0 }
    $anchor = [regex]::Match($Html, '(?s)<a href="/subtitles/[^"]*">(.*?)</a>').Groups[1].Value
    $names = @(($anchor -replace '(?s)<span.*?</span>', '') -split '<br\s*/?>' |
            ForEach-Object { [System.Net.WebUtility]::HtmlDecode($_).Trim() } | Where-Object { $_ })
    $bestName = $slug
    $bestShared = 0
    foreach ($name in $names) {
        $theirs = Get-DlReleaseToken -Name $name
        $shared = @($VideoToken | Where-Object { $theirs -contains $_ }).Count
        if ($shared -gt $bestShared -or $bestName -eq $slug) {
            $bestShared = $shared
            $bestName = $name
        }
    }
    [pscustomobject]@{
        Id      = $slug
        Name    = $bestName
        Url     = "$DownloadUrl/$slug.zip"
        ImdbId  = $ImdbNumber.TrimStart('0')
        Hash    = $false
        HI      = $false
        LastCue = 0
        Score   = [Math]::Round([Math]::Min($bestShared, 6) + [Math]::Log10([Math]::Max($rating, 0) + 1), 2)
        Source  = 'yify'
    }
}

function Get-YifySubsCandidate {
    <#
    .SYNOPSIS
    The subtitles YIFY Subtitles lists for a film in the wanted language, best release match first (Id, Name, Url, ImdbId, Score, Source).
    .DESCRIPTION
    A film the site does not have (HTTP 404) gives none; other site or network failures throw.
    .PARAMETER ImdbId
    The film's IMDb id, with or without tt.
    .PARAMETER VideoName
    The video's file name without extension, matched against each release name.
    .PARAMETER Language
    The subtitle language, ISO 639-2 (eng).
    .PARAMETER BaseUrl
    The site address; defaults to https://yts-subs.com.
    .PARAMETER DownloadUrl
    Where the zips are served from; defaults to https://subtitles.yts-subs.com/subtitles.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ImdbId,
        [Parameter(Mandatory)][string]$VideoName,
        [string]$Language = 'eng',
        [string]$BaseUrl,
        [string]$DownloadUrl
    )

    $languageName = Get-YifySubsLanguageName -Language $Language
    if (-not $languageName) {
        return @()
    }
    $base = if ($BaseUrl) { $BaseUrl.TrimEnd('/') } else { $script:YIFYSUBS_DEFAULT_BASE }
    $download = if ($DownloadUrl) { $DownloadUrl.TrimEnd('/') } else { $script:YIFYSUBS_DEFAULT_DOWNLOAD }
    $imdb = ($ImdbId -replace '^tt', '').TrimStart('0').PadLeft(7, '0')
    try {
        $page = Invoke-DlHttp -Uri "$base/movie-imdb/tt$imdb" -Headers @{ 'User-Agent' = $script:YIFYSUBS_USER_AGENT } -TimeoutSec 30
    } catch {
        if ($_.Exception.Data['StatusCode'] -eq 404) {
            return @()
        }
        throw
    }
    $tokens = @(Get-DlReleaseToken -Name $VideoName)
    $ranked = foreach ($row in [regex]::Matches([string]$page, $script:YIFYSUBS_ROW_PATTERN)) {
        ConvertFrom-YifySubsRow -Html $row.Value -LanguageName $languageName -ImdbNumber $imdb -VideoToken $tokens -DownloadUrl $download
    }
    return @($ranked | Sort-Object -Property Score -Descending)
}

function Get-YifySubsBytes {
    <#
    .SYNOPSIS
    Downloads one YIFY subtitle zip and returns the raw bytes of its largest .srt; throws when the answer holds none.
    .PARAMETER Candidate
    A candidate from Get-YifySubsCandidate; its Url is fetched.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param([Parameter(Mandatory)]$Candidate)

    $bytes = Invoke-DlHttp -Uri $Candidate.Url -As Bytes -Headers @{ 'User-Agent' = $script:YIFYSUBS_USER_AGENT } -TimeoutSec 60
    if ($bytes.Length -lt 2 -or $bytes[0] -ne 0x50 -or $bytes[1] -ne 0x4B) {
        throw 'YIFY Subtitles returned no subtitle archive'
    }
    $work = Join-Path ([System.IO.Path]::GetTempPath()) ('dl-yify-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $zip = Join-Path (Initialize-DlDirectory -Path $work) 'subtitle.zip'
        [System.IO.File]::WriteAllBytes($zip, $bytes)
        $files = @(Expand-DlZipArchive -Path $zip -Destination (Join-Path $work 'out') -Filter '.srt' -Flatten)
        if ($files.Count -eq 0) {
            throw 'YIFY Subtitles returned no subtitle archive'
        }
        $largest = $files | Sort-Object -Property { (Get-Item -LiteralPath $_).Length } -Descending | Select-Object -First 1
        return , [System.IO.File]::ReadAllBytes($largest)
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}
