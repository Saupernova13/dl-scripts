# OpenSubtitles client for dlsubs: the open REST search at rest.opensubtitles.org, which
# needs no account or API key. It looks subtitles up by the file's own hash (exact release)
# and by IMDb id.

if (-not (Get-Command -Name Get-DlDataRoot -ErrorAction SilentlyContinue)) {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/Platform.ps1')
}

$script:DlSubsApi = 'https://rest.opensubtitles.org/search'
$script:DlSubsUserAgent = 'TemporaryUserAgent'   # the agent the open API accepts without registration
$script:DlSubsMinGap = [TimeSpan]::FromSeconds(1)
$script:DlSubsLastCall = [datetime]::MinValue

# The OpenSubtitles hash: file size plus the 64-bit little-endian word sums of the first
# and last 64 KiB, modulo 2^64. Identifies one exact release.
function Get-DlMovieHash {
    param([Parameter(Mandatory)][string]$Path)
    $fs = [IO.File]::OpenRead($Path)
    try {
        $len = $fs.Length
        $chunk = [int][math]::Min([int64]65536, $len)
        $mod = [decimal]18446744073709551616
        $hash = [decimal]$len
        $buf = New-Object byte[] 65536
        foreach ($pos in @(0, ($len - $chunk))) {
            [void]$fs.Seek($pos, 'Begin')
            [Array]::Clear($buf, 0, $buf.Length)
            [void]$fs.Read($buf, 0, $chunk)
            for ($i = 0; $i -lt $chunk; $i += 8) { $hash = ($hash + [BitConverter]::ToUInt64($buf, $i)) % $mod }
        }
        return [pscustomobject]@{ Size = $len; Hash = ('{0:x16}' -f [uint64]$hash) }
    } finally { $fs.Close() }
}

# The daily download limit outlives a run (agents run dlsubs once per film), and further attempts
# while over it risk an IP block, so the refusal time is kept on disk.
$script:DlSubsLimitFile = Join-Path (Get-DlDataRoot) 'dlsubs-opensubtitles-limit.txt'

function Set-DlSubsDownloadLimit {
    $dir = Split-Path -Parent $script:DlSubsLimitFile
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($script:DlSubsLimitFile, [datetime]::UtcNow.ToString('o', [Globalization.CultureInfo]::InvariantCulture))
}

# $true while the last refusal is less than 24 h old. A garbled file counts as no limit.
function Test-DlSubsDownloadLimit {
    if (-not (Test-Path -LiteralPath $script:DlSubsLimitFile)) { return $false }
    $at = [datetime]::MinValue
    $text = ([IO.File]::ReadAllText($script:DlSubsLimitFile)).Trim()
    if (-not [datetime]::TryParse($text, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind, [ref]$at)) { return $false }
    if (([datetime]::UtcNow - $at.ToUniversalTime()) -lt [TimeSpan]::FromHours(24)) { return $true }
    Remove-Item -LiteralPath $script:DlSubsLimitFile -ErrorAction SilentlyContinue
    return $false
}

function Wait-DlSubsRateLimit {
    $wait = $script:DlSubsMinGap - ((Get-Date) - $script:DlSubsLastCall)
    if ($wait -gt [TimeSpan]::Zero) { Start-Sleep -Milliseconds ([int]$wait.TotalMilliseconds) }
    $script:DlSubsLastCall = Get-Date
}

# One search. Segments must be name -> value; the API wants them in alphabetical order.
function Invoke-DlSubsSearch {
    param([Parameter(Mandatory)][hashtable]$Segments)
    $path = ($Segments.Keys | Sort-Object | ForEach-Object {
        '{0}-{1}' -f $_, [uri]::EscapeDataString(([string]$Segments[$_]).ToLowerInvariant())
    }) -join '/'
    Wait-DlSubsRateLimit
    $r = Invoke-RestMethod -Uri "$script:DlSubsApi/$path" -UserAgent $script:DlSubsUserAgent -TimeoutSec 30
    # An empty result arrives as one empty object; keep only real entries.
    @($r | Where-Object { $_.IDSubtitleFile })
}

# Title and year from a release folder or file name: "Movie Name (1999) [1080p]",
# "Movie.Name.1999.1080p.BluRay" and the like.
function Get-DlTitleYear {
    param([Parameter(Mandatory)][string]$Name)
    $m = [regex]::Match($Name, '^(?<t>.+)[\s._\-(\[]+(?<y>(?:19|20)\d\d)(?!\d)')
    if (-not $m.Success) {
        return [pscustomobject]@{ Title = (($Name -replace '[._]', ' ') -replace '\s+', ' ').Trim(); Year = 0 }
    }
    $title = (($m.Groups['t'].Value -replace '[._]', ' ') -replace '\s+', ' ').Trim(' ', '-', '(', '[')
    return [pscustomobject]@{ Title = $title; Year = [int]$m.Groups['y'].Value }
}

# The IMDb id OpenSubtitles files a title under, found by a text search narrowed to the
# year. Returns the numeric part as a string, or $null.
function Find-DlImdbId {
    param([Parameter(Mandatory)][string]$Title, [int]$Year, [string]$Language = 'eng')
    $hits = Invoke-DlSubsSearch @{ query = $Title; sublanguageid = $Language }
    $hits = @($hits | Where-Object { $_.MovieKind -eq 'movie' -and (-not $Year -or [math]::Abs([int]$_.MovieYear - $Year) -le 1) })
    if (-not $hits) { return $null }
    $want = ConvertTo-DlTitleKey $Title
    # A film of the right year but another title (3 Little Pigs -> Stuart Little) is no match.
    $groups = @($hits | Group-Object IDMovieImdb | Where-Object {
        $key = ConvertTo-DlTitleKey $_.Group[0].MovieName
        $key -eq $want -or ($key.Length -ge 4 -and $want.Length -ge 4 -and ($key.StartsWith($want) -or $want.StartsWith($key)))
    })
    if (-not $groups) { return $null }
    $best = $groups | Sort-Object @(
        @{ Expression = { if ((ConvertTo-DlTitleKey $_.Group[0].MovieName) -eq $want) { 1 } else { 0 } }; Descending = $true },
        @{ Expression = { if ([int]$_.Group[0].MovieYear -eq $Year) { 1 } else { 0 } }; Descending = $true },
        @{ Expression = 'Count'; Descending = $true }
    ) | Select-Object -First 1
    return $best.Name
}

function ConvertTo-DlTitleKey {
    param([string]$Title)
    return (($Title.ToLowerInvariant() -replace '&', 'and') -replace '[^a-z0-9]', '')
}

function ConvertFrom-DlSubsDuration {
    param([string]$Text)
    if ($Text -match '^(\d+):(\d\d):(\d\d)') { return [int]$Matches[1] * 3600 + [int]$Matches[2] * 60 + [int]$Matches[3] }
    return 0
}

function Get-DlReleaseTokens {
    param([string]$Name)
    @(($Name.ToLowerInvariant() -split '[^a-z0-9]+') | Where-Object { $_ -and $_ -notmatch '^(19|20)\d\d$' -and $_ -notin @('srt','eng','english','en','the','and','of') })
}

# Ranks search results for one video, best first. Drops anything that cannot be the whole
# film in the right language: other formats, multi-CD sets, forced-only, machine
# translations, and subtitles that end long before or after the video.
function Get-DlSubtitleCandidates {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Results,
        [Parameter(Mandatory)][string]$VideoName,
        [double]$Duration,
        [double]$Fps
    )
    $mine = Get-DlReleaseTokens $VideoName
    $seen = @{}
    $ranked = foreach ($r in $Results) {
        if ($seen.ContainsKey($r.IDSubtitleFile)) { continue }
        $seen[$r.IDSubtitleFile] = $true
        if ($r.SubFormat -ne 'srt' -or $r.SubSumCD -ne '1' -or $r.SubForeignPartsOnly -eq '1' -or
            $r.SubAutoTranslation -eq '1' -or $r.SubBad -eq '1') { continue }
        $last = ConvertFrom-DlSubsDuration $r.SubLastTS
        if ($Duration -gt 0 -and $last -gt 0) {
            if ($last -gt $Duration * 1.06 + 60 -or $last -lt $Duration * 0.6) { continue }
        }
        $theirs = Get-DlReleaseTokens "$($r.MovieReleaseName) $($r.SubFileName)"
        $shared = @($mine | Where-Object { $theirs -contains $_ }).Count
        $score = [math]::Min($shared, 6) + [math]::Log10([double]$r.SubDownloadsCnt + 1)
        if ($r.MatchedBy -eq 'moviehash') { $score += 20 }
        if ($r.SubHearingImpaired -eq '1') { $score -= 1 }
        $theirFps = 0.0
        [void][double]::TryParse($r.MovieFPS, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$theirFps)
        if ($Fps -gt 0 -and $theirFps -gt 0 -and [math]::Abs($theirFps - $Fps) -lt 0.05) { $score += 1 }
        [pscustomobject]@{
            Id       = $r.IDSubtitleFile
            Name     = $(if ($r.MovieReleaseName) { $r.MovieReleaseName.Trim() } else { $r.SubFileName })
            Url      = $r.SubDownloadLink
            ImdbId   = $r.IDMovieImdb
            Hash     = ($r.MatchedBy -eq 'moviehash')
            HI       = ($r.SubHearingImpaired -eq '1')
            LastCue  = $last
            Source   = 'opensubtitles'
            Score    = [math]::Round($score, 2)
        }
    }
    @($ranked | Sort-Object Score -Descending)
}

# Every candidate for a video: exact-hash matches first, then everything filed under its
# IMDb id. The IMDb id comes from -ImdbId, a hash match, or a title search.
function Find-DlSubtitles {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Language = 'eng',
        [string]$ImdbId,
        [double]$Duration,
        [double]$Fps
    )
    $results = New-Object System.Collections.Generic.List[object]
    $h = Get-DlMovieHash $Path
    foreach ($r in (Invoke-DlSubsSearch @{ moviebytesize = $h.Size; moviehash = $h.Hash; sublanguageid = $Language })) { $results.Add($r) }
    $imdb = ($ImdbId -replace '^tt', '').TrimStart('0')
    if (-not $imdb -and $results.Count) {
        $imdb = ($results | Group-Object IDMovieImdb | Sort-Object Count -Descending | Select-Object -First 1).Name
    }
    $folder = Split-Path (Split-Path $Path -Parent) -Leaf
    $ty = Get-DlTitleYear $folder
    if (-not $ty.Year) { $ty = Get-DlTitleYear ([IO.Path]::GetFileNameWithoutExtension($Path)) }
    if (-not $imdb) { $imdb = Find-DlImdbId -Title $ty.Title -Year $ty.Year -Language $Language }
    if ($imdb) {
        foreach ($r in (Invoke-DlSubsSearch @{ imdbid = $imdb; sublanguageid = $Language })) { $results.Add($r) }
    }
    $candidates = Get-DlSubtitleCandidates -Results $results.ToArray() -VideoName ([IO.Path]::GetFileNameWithoutExtension($Path)) -Duration $Duration -Fps $Fps
    [pscustomobject]@{ ImdbId = $imdb; Title = $ty.Title; Year = $ty.Year; Candidates = $candidates }
}

# Downloads one subtitle and returns its text. OpenSubtitles serves it gzipped.
function Get-DlSubtitleText {
    param([Parameter(Mandatory)][object]$Candidate)
    if ($Candidate.Source -eq 'yify') { return Get-DlYifySubtitleText $Candidate }
    Wait-DlSubsRateLimit
    $tmp = [IO.Path]::GetTempFileName()
    try {
        try {
            Invoke-WebRequest -Uri $Candidate.Url -UserAgent $script:DlSubsUserAgent -OutFile $tmp -TimeoutSec 60 -UseBasicParsing
        } catch [Net.WebException] {
            # Over the daily download limit the site answers 404 with an HTML warning, and keeps
            # counting further attempts towards an IP block, so the batch must stop here.
            if (-not $_.Exception.Response) { throw }
            throw "OpenSubtitles refused the download: HTTP $([int]$_.Exception.Response.StatusCode) (usually the daily download limit; it lifts after about 24 hours)"
        }
        $bytes = [IO.File]::ReadAllBytes($tmp)
    } finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    if ($bytes.Length -lt 2 -or $bytes[0] -ne 0x1f -or $bytes[1] -ne 0x8b) {
        # Not gzip: the site answered with a message, e.g. a download limit.
        $msg = [Text.Encoding]::UTF8.GetString($bytes, 0, [math]::Min(200, $bytes.Length)) -replace '\s+', ' '
        throw "OpenSubtitles refused the download: $msg"
    }
    $in = New-Object IO.MemoryStream(, $bytes)
    $gz = New-Object IO.Compression.GZipStream($in, [IO.Compression.CompressionMode]::Decompress)
    $out = New-Object IO.MemoryStream
    try { $gz.CopyTo($out) } finally { $gz.Dispose(); $in.Dispose() }
    return ConvertFrom-DlSubtitleBytes $out.ToArray()
}
