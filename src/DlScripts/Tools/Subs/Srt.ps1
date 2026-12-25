# Subtitle text for dl subs: reading .srt, .vtt, .ass and .ssa, cleaning cues, and writing .srt.

# Cue text that is an advert or a credit, not dialogue. Matched against a whole cue.
$script:SUBS_AD_PATTERN = '(?i)opensubtitles|osdb|\byts\b|yify|subscene|addic7ed|podnapisi|www\.|https?://|' +
    '\.(com|org|net)\b|support us|vip member|advertise your|do you want subtitles|' +
    '(subtitles?|subs|sync(ed|hronized)?|corrected|ripped|encoded|translated)( and \w+)? by\b'

# Subtitle files arrive as UTF-8, UTF-16 or a legacy code page. A BOM decides; otherwise
# strict UTF-8, and Windows-1252 when that fails (the usual code page for English subs).
function ConvertFrom-DlSubtitleBytes {
    param([Parameter(Mandatory)][byte[]]$Bytes)
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return [Text.Encoding]::UTF8.GetString($Bytes, 3, $Bytes.Length - 3)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return [Text.Encoding]::Unicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        return [Text.Encoding]::BigEndianUnicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }
    try {
        return (New-Object Text.UTF8Encoding($false, $true)).GetString($Bytes)
    } catch {
        return [Text.Encoding]::GetEncoding(1252).GetString($Bytes)
    }
}

function ConvertFrom-DlSrtTime {
    param([string]$H, [string]$M, [string]$S, [string]$Ms)
    return [int]$H * 3600 + [int]$M * 60 + [int]$S + [int]($Ms.PadRight(3, '0').Substring(0, 3)) / 1000.0
}

# Cues as objects with Start and End in seconds and Text. Tolerates missing or wrong cue
# numbers, '.' for ',', no hours (.vtt), and stray blank lines inside a cue.
function ConvertFrom-DlSrt {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $time = '(?:(\d+):)?(\d{1,2}):(\d{1,2})[,.](\d{1,3})\s*-->\s*(?:(\d+):)?(\d{1,2}):(\d{1,2})[,.](\d{1,3})'
    $lines = $Text -split '\r?\n'
    $cues = New-Object System.Collections.Generic.List[object]
    $current = $null
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $m = [regex]::Match($lines[$i], $time)
        if ($m.Success) {
            if ($current) { $cues.Add($current) }
            $g = $m.Groups
            $current = [pscustomobject]@{
                Start = ConvertFrom-DlSrtTime $g[1].Value $g[2].Value $g[3].Value $g[4].Value
                End   = ConvertFrom-DlSrtTime $g[5].Value $g[6].Value $g[7].Value $g[8].Value
                Lines = New-Object System.Collections.Generic.List[string]
            }
            continue
        }
        if (-not $current) { continue }
        $line = $lines[$i].Trim()
        # A bare number followed by a timing line is the next cue's index, not text.
        if ($line -match '^\d+$' -and $i + 1 -lt $lines.Count -and [regex]::IsMatch($lines[$i + 1], $time)) { continue }
        if ($line) { $current.Lines.Add($line) }
    }
    if ($current) { $cues.Add($current) }
    foreach ($c in $cues) {
        [pscustomobject]@{ Start = $c.Start; End = $c.End; Text = ($c.Lines -join "`n") }
    }
}

# The same cues from the Dialogue lines of an .ass or .ssa file, without styling. Drawings are left out.
function ConvertFrom-DlAss {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    # Layer, Start, End, six style fields, then the text, which may hold commas itself.
    $line = '(?m)^Dialogue:[^,\n]*,\s*(\d+):(\d{1,2}):(\d{1,2})\.(\d{1,3})\s*,\s*(\d+):(\d{1,2}):(\d{1,2})\.(\d{1,3})\s*,(?:[^,\n]*,){6}([^\r\n]*)'
    foreach ($m in [regex]::Matches($Text, $line)) {
        $g = $m.Groups
        if ($g[9].Value -match '\{[^}]*\\p[1-9]') { continue }
        [pscustomobject]@{
            Start = ConvertFrom-DlSrtTime $g[1].Value $g[2].Value $g[3].Value $g[4].Value
            End   = ConvertFrom-DlSrtTime $g[5].Value $g[6].Value $g[7].Value $g[8].Value
            Text  = ($g[9].Value -replace '\{[^}]*\}' -creplace '\\[Nn]', "`n" -replace '\\h', ' ').Trim()
        }
    }
}

# The cues of a subtitle file of any supported kind, told apart by its text: the name can lie.
function ConvertFrom-DlSubtitle {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    if ($Text -match '(?m)^\s*\[Events\]') { return (ConvertFrom-DlAss -Text $Text) }
    return (ConvertFrom-DlSrt -Text $Text)
}

# Drops adverts, credits and empty cues, and sorts by start time.
function Get-DlCleanCues {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Cues)
    $Cues |
        Where-Object { $_.Text -and $_.End -gt $_.Start -and $_.Text -notmatch $script:SUBS_AD_PATTERN } |
        Sort-Object Start
}

function Format-DlSrtTime {
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }
    $ms = [int64][math]::Round($Seconds * 1000)
    $t = [TimeSpan]::FromMilliseconds($ms)
    return '{0:00}:{1:00}:{2:00},{3:000}' -f [math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds, $t.Milliseconds
}

# Applies t' = Scale * t + Offset and drops cues that end up before zero.
function ConvertTo-DlSrt {
    param(
        [Parameter(Mandatory)][object[]]$Cues,
        [double]$Scale = 1.0,
        [double]$Offset = 0.0
    )
    $sb = New-Object Text.StringBuilder
    $n = 0
    foreach ($c in $Cues) {
        $start = $Scale * $c.Start + $Offset
        $end = $Scale * $c.End + $Offset
        if ($end -le 0) { continue }
        $n++
        [void]$sb.Append("$n`r`n$(Format-DlSrtTime $start) --> $(Format-DlSrtTime $end)`r`n$($c.Text -replace "`n", "`r`n")`r`n`r`n")
    }
    return $sb.ToString()
}

# Share of words that are common English function words. English dialogue scores well
# above 0.2; other languages score near zero.
function Get-DlEnglishScore {
    param([AllowEmptyString()][string]$Text)
    $words = [regex]::Matches($Text.ToLowerInvariant(), "[a-z']+")
    if ($words.Count -lt 50) { return 0 }
    $common = @('the','you','i','to','a','and','it','is','of','that','what','in','me','we','this','my',
                'your','do','no','don''t','i''m','it''s','he','on','be','have','for','not','are','was',
                'just','know','with','can','all','so','but','get','she','they','yes','here','there')
    $set = New-Object 'System.Collections.Generic.HashSet[string]' (,[string[]]$common)
    $hit = 0
    foreach ($w in $words) { if ($set.Contains($w.Value)) { $hit++ } }
    return $hit / $words.Count
}
