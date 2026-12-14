# Ranking OpenSubtitles search rows into candidates, and finding every candidate for one video.

function ConvertFrom-OpenSubtitlesDuration {
    [CmdletBinding()]
    [OutputType([int])]
    param([string]$Text)

    if ($Text -match '^(\d+):(\d\d):(\d\d)') {
        return [int]$Matches[1] * 3600 + [int]$Matches[2] * 60 + [int]$Matches[3]
    }
    return 0
}

function Get-OpenSubtitlesCandidate {
    <#
    .SYNOPSIS
    Ranks search rows for one video, best first: Id, Name, Url, ImdbId, Hash, HI, LastCue, Source, Score.
    .DESCRIPTION
    Drops anything that cannot be the whole film in the right language: other formats, multi-CD
    sets, forced-only, machine translations and subtitles that end long before or after the video.
    A hash match scores highest, then release-name words in common, then popularity.
    .PARAMETER Result
    The rows from Search-OpenSubtitles.
    .PARAMETER VideoName
    The video's file name without extension, matched against each release name.
    .PARAMETER Duration
    The video's length in seconds (0 when unknown).
    .PARAMETER Fps
    The video's frame rate (0 when unknown); a subtitle made for the same rate scores a little higher.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Result,
        [Parameter(Mandatory)][string]$VideoName,
        [double]$Duration,
        [double]$Fps
    )

    $mine = Get-DlReleaseToken -Name $VideoName
    $seen = @{}
    $ranked = foreach ($row in $Result) {
        if ($seen.ContainsKey($row.IDSubtitleFile)) { continue }
        $seen[$row.IDSubtitleFile] = $true
        if ($row.SubFormat -ne 'srt' -or $row.SubSumCD -ne '1' -or $row.SubForeignPartsOnly -eq '1' -or
            $row.SubAutoTranslation -eq '1' -or $row.SubBad -eq '1') { continue }
        $last = ConvertFrom-OpenSubtitlesDuration -Text $row.SubLastTS
        if ($Duration -gt 0 -and $last -gt 0 -and ($last -gt $Duration * 1.06 + 60 -or $last -lt $Duration * 0.6)) { continue }
        $theirs = Get-DlReleaseToken -Name "$($row.MovieReleaseName) $($row.SubFileName)"
        $shared = @($mine | Where-Object { $theirs -contains $_ }).Count
        $score = [Math]::Min($shared, 6) + [Math]::Log10([double]$row.SubDownloadsCnt + 1)
        if ($row.MatchedBy -eq 'moviehash') { $score += 20 }
        if ($row.SubHearingImpaired -eq '1') { $score -= 1 }
        $theirFps = 0.0
        [void][double]::TryParse($row.MovieFPS, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$theirFps)
        if ($Fps -gt 0 -and $theirFps -gt 0 -and [Math]::Abs($theirFps - $Fps) -lt 0.05) { $score += 1 }
        [pscustomobject]@{
            Id      = $row.IDSubtitleFile
            Name    = $(if ($row.MovieReleaseName) { $row.MovieReleaseName.Trim() } else { $row.SubFileName })
            Url     = $row.SubDownloadLink
            ImdbId  = $row.IDMovieImdb
            Hash    = ($row.MatchedBy -eq 'moviehash')
            HI      = ($row.SubHearingImpaired -eq '1')
            LastCue = $last
            Source  = 'opensubtitles'
            Score   = [Math]::Round($score, 2)
        }
    }
    return @($ranked | Sort-Object -Property Score -Descending)
}

function Find-OpenSubtitles {
    <#
    .SYNOPSIS
    Every candidate for a video: exact-hash matches first, then everything filed under its IMDb id. Returns ImdbId, Title, Year and Candidates.
    .DESCRIPTION
    The IMDb id comes from -ImdbId, a hash match, or a title search using the name and year of the
    video's folder (or of the file name when the folder has no year).
    .PARAMETER Path
    The video file; its hash is computed from the file.
    .PARAMETER Language
    The subtitle language, ISO 639-2 (eng).
    .PARAMETER ImdbId
    The film's IMDb id (with or without tt), when the name is ambiguous.
    .PARAMETER Duration
    The video's length in seconds.
    .PARAMETER Fps
    The video's frame rate.
    .PARAMETER BaseUrl
    The REST address; defaults to https://rest.opensubtitles.org.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Language = 'eng',
        [string]$ImdbId,
        [double]$Duration,
        [double]$Fps,
        [string]$BaseUrl
    )

    $rows = New-Object System.Collections.Generic.List[object]
    $hash = Get-OpenSubtitlesHash -Path $Path
    foreach ($row in (Search-OpenSubtitles -Segment @{ moviebytesize = $hash.Size; moviehash = $hash.Hash; sublanguageid = $Language } -BaseUrl $BaseUrl)) {
        $rows.Add($row)
    }
    $imdb = ($ImdbId -replace '^tt', '').TrimStart('0')
    if (-not $imdb -and $rows.Count -gt 0) {
        $imdb = ($rows | Group-Object -Property IDMovieImdb | Sort-Object -Property Count -Descending | Select-Object -First 1).Name
    }
    $folder = Split-Path -Path (Split-Path -Path $Path -Parent) -Leaf
    $titleYear = Get-OpenSubtitlesTitleYear -Name $folder
    if (-not $titleYear.Year) {
        $titleYear = Get-OpenSubtitlesTitleYear -Name ([System.IO.Path]::GetFileNameWithoutExtension($Path))
    }
    if (-not $imdb) {
        $imdb = Find-OpenSubtitlesImdbId -Title $titleYear.Title -Year $titleYear.Year -Language $Language -BaseUrl $BaseUrl
    }
    if ($imdb) {
        foreach ($row in (Search-OpenSubtitles -Segment @{ imdbid = $imdb; sublanguageid = $Language } -BaseUrl $BaseUrl)) {
            $rows.Add($row)
        }
    }
    $candidates = Get-OpenSubtitlesCandidate -Result $rows.ToArray() -VideoName ([System.IO.Path]::GetFileNameWithoutExtension($Path)) -Duration $Duration -Fps $Fps
    return [pscustomobject]@{ ImdbId = $imdb; Title = $titleYear.Title; Year = $titleYear.Year; Candidates = $candidates }
}

function Get-OpenSubtitlesBytes {
    <#
    .SYNOPSIS
    Downloads one subtitle (the site serves it gzipped) and returns its raw bytes; throws "OpenSubtitles refused the download" when the site answers with an error or a message instead.
    .DESCRIPTION
    Over the daily download limit the site answers 404 with an HTML warning, and keeps counting
    further attempts towards an IP block, so the caller should stop downloading from it on that
    message. A network failure passes through unchanged.
    .PARAMETER Candidate
    A candidate from Get-OpenSubtitlesCandidate; its Url is fetched.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param([Parameter(Mandatory)]$Candidate)

    Wait-OpenSubtitlesGap
    try {
        $bytes = Invoke-DlHttp -Uri $Candidate.Url -As Bytes -Headers @{ 'User-Agent' = $script:OPENSUBTITLES_USER_AGENT } -TimeoutSec 60 -MaxAttempts 1
    } catch {
        $status = $_.Exception.Data['StatusCode']
        if (-not $status) {
            throw
        }
        throw "OpenSubtitles refused the download: HTTP $([int]$status) (usually the daily download limit; it lifts after about 24 hours)"
    }
    if ($bytes.Length -lt 2 -or $bytes[0] -ne 0x1f -or $bytes[1] -ne 0x8b) {
        $message = [System.Text.Encoding]::UTF8.GetString($bytes, 0, [Math]::Min(200, $bytes.Length)) -replace '\s+', ' '
        throw "OpenSubtitles refused the download: $message"
    }
    $inStream = New-Object System.IO.MemoryStream -ArgumentList (, $bytes)
    $gzip = New-Object System.IO.Compression.GZipStream -ArgumentList $inStream, ([System.IO.Compression.CompressionMode]::Decompress)
    $outStream = New-Object System.IO.MemoryStream
    try {
        $gzip.CopyTo($outStream)
    } finally {
        $gzip.Dispose()
        $inStream.Dispose()
    }
    return , $outStream.ToArray()
}
