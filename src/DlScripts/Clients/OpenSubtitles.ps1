# OpenSubtitles through its open REST search at rest.opensubtitles.org, which needs no account or API
# key: subtitles by the file's own hash (an exact release) and by IMDb id, and their download. Which
# candidate to try and whether its timing fits are the subs tool's; so is remembering the daily limit.

$script:OPENSUBTITLES_DEFAULT_BASE = 'https://rest.opensubtitles.org'
$script:OPENSUBTITLES_USER_AGENT = 'TemporaryUserAgent'   # the agent the open API accepts without registration
$script:OPENSUBTITLES_MIN_GAP_SECONDS = 1.0
$script:OPENSUBTITLES_LAST_CALL = [datetime]::MinValue
$script:OPENSUBTITLES_FIELDS = @(
    'IDSubtitleFile', 'SubFormat', 'SubSumCD', 'SubForeignPartsOnly', 'SubAutoTranslation', 'SubBad',
    'SubLastTS', 'MovieReleaseName', 'SubFileName', 'SubDownloadsCnt', 'MatchedBy', 'SubHearingImpaired',
    'MovieFPS', 'SubDownloadLink', 'IDMovieImdb', 'MovieKind', 'MovieName', 'MovieYear'
)

function Get-OpenSubtitlesBaseUrl {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$BaseUrl)

    if (-not $BaseUrl) {
        $BaseUrl = $script:OPENSUBTITLES_DEFAULT_BASE
    }
    return $BaseUrl.TrimEnd('/')
}

function Get-OpenSubtitlesHash {
    <#
    .SYNOPSIS
    The OpenSubtitles hash of a file (size plus the 64-bit word sums of its first and last 64 KiB), which identifies one exact release.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $length = $stream.Length
        $chunk = [int][Math]::Min([int64]65536, $length)
        $modulus = [decimal]18446744073709551616
        $hash = [decimal]$length
        $buffer = New-Object byte[] 65536
        foreach ($position in @(0, ($length - $chunk))) {
            [void]$stream.Seek($position, 'Begin')
            [Array]::Clear($buffer, 0, $buffer.Length)
            [void]$stream.Read($buffer, 0, $chunk)
            for ($index = 0; $index -lt $chunk; $index += 8) {
                $hash = ($hash + [BitConverter]::ToUInt64($buffer, $index)) % $modulus
            }
        }
        return [pscustomobject]@{ Size = $length; Hash = ('{0:x16}' -f [uint64]$hash) }
    } finally {
        $stream.Close()
    }
}

function Wait-OpenSubtitlesGap {
    # One request a second at most; the site blocks hammering clients.
    [CmdletBinding()]
    param()

    $now = Get-DlUtcNow
    $wait = $script:OPENSUBTITLES_MIN_GAP_SECONDS - ($now - $script:OPENSUBTITLES_LAST_CALL).TotalSeconds
    if ($wait -gt 0) {
        Wait-DlDelay -Seconds $wait
    }
    $script:OPENSUBTITLES_LAST_CALL = Get-DlUtcNow
}

function ConvertTo-OpenSubtitlesRow {
    # Every field the ranking reads, as a string, so a field the API leaves out reads as empty.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Result)

    $row = [ordered]@{}
    foreach ($name in $script:OPENSUBTITLES_FIELDS) {
        $property = $Result.PSObject.Properties[$name]
        $row[$name] = if ($property -and $null -ne $property.Value) { [string]$property.Value } else { '' }
    }
    return [pscustomobject]$row
}

function Search-OpenSubtitles {
    <#
    .SYNOPSIS
    One search: the rows that match name-value segments such as imdbid, moviehash or query.
    .PARAMETER Segment
    Search terms by name (imdbid, moviebytesize, moviehash, query, sublanguageid); the API wants them in alphabetical order, lowercased.
    .PARAMETER BaseUrl
    The REST address; defaults to https://rest.opensubtitles.org.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Segment,
        [string]$BaseUrl
    )

    $base = Get-OpenSubtitlesBaseUrl -BaseUrl $BaseUrl
    $path = (($Segment.Keys | Sort-Object | ForEach-Object {
                '{0}-{1}' -f $_, [uri]::EscapeDataString(([string]$Segment[$_]).ToLowerInvariant())
            }) -join '/')
    Wait-OpenSubtitlesGap
    $answer = Invoke-DlHttp -Uri "$base/search/$path" -As Json -Headers @{ 'User-Agent' = $script:OPENSUBTITLES_USER_AGENT } -TimeoutSec 30
    # An empty result arrives as one empty object; keep only real entries.
    return @(@($answer) | Where-Object { $_ -and $_.PSObject.Properties['IDSubtitleFile'] } | ForEach-Object { ConvertTo-OpenSubtitlesRow -Result $_ })
}

function Get-OpenSubtitlesTitleYear {
    <#
    .SYNOPSIS
    The title and the last year of a release folder or file name: "Movie Name (1999) [1080p]", "Movie.Name.1999.1080p.BluRay".
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $match = [regex]::Match($Name, '^(?<t>.+)[\s._\-(\[]+(?<y>(?:19|20)\d\d)(?!\d)')
    if (-not $match.Success) {
        return [pscustomobject]@{ Title = (($Name -replace '[._]', ' ') -replace '\s+', ' ').Trim(); Year = 0 }
    }
    $title = (($match.Groups['t'].Value -replace '[._]', ' ') -replace '\s+', ' ').Trim(' ', '-', '(', '[')
    return [pscustomobject]@{ Title = $title; Year = [int]$match.Groups['y'].Value }
}

function ConvertTo-OpenSubtitlesTitleKey {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Title)

    return (($Title.ToLowerInvariant() -replace '&', 'and') -replace '[^a-z0-9]', '')
}

function Find-OpenSubtitlesImdbId {
    <#
    .SYNOPSIS
    The IMDb id (digits only) OpenSubtitles files a title under, from a text search narrowed to the year; $null when no film of that title is found.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Title,
        [int]$Year,
        [string]$Language = 'eng',
        [string]$BaseUrl
    )

    $hits = @(Search-OpenSubtitles -Segment @{ query = $Title; sublanguageid = $Language } -BaseUrl $BaseUrl)
    $hits = @($hits | Where-Object { $_.MovieKind -eq 'movie' -and (-not $Year -or [Math]::Abs([int]$_.MovieYear - $Year) -le 1) })
    if ($hits.Count -eq 0) {
        return $null
    }
    $want = ConvertTo-OpenSubtitlesTitleKey -Title $Title
    # A film of the right year but another title (3 Little Pigs -> Stuart Little) is no match.
    $groups = @($hits | Group-Object -Property IDMovieImdb | Where-Object {
            $key = ConvertTo-OpenSubtitlesTitleKey -Title $_.Group[0].MovieName
            $key -eq $want -or ($key.Length -ge 4 -and $want.Length -ge 4 -and ($key.StartsWith($want) -or $want.StartsWith($key)))
        })
    if ($groups.Count -eq 0) {
        return $null
    }
    $best = $groups | Sort-Object @(
        @{ Expression = { if ((ConvertTo-OpenSubtitlesTitleKey -Title $_.Group[0].MovieName) -eq $want) { 1 } else { 0 } }; Descending = $true },
        @{ Expression = { if ([int]$_.Group[0].MovieYear -eq $Year) { 1 } else { 0 } }; Descending = $true },
        @{ Expression = 'Count'; Descending = $true }
    ) | Select-Object -First 1
    return $best.Name
}
