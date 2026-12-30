# Matching a title against a Redump archive index (the PS2 torrent's or the Wii set's), and the title tokenising
# every rom matcher shares. Strict, because the archive always has the base game:
#   - every query word, numbers included, must appear in the title;
#   - demos, betas and prototypes are always rejected;
#   - editions (FES, Undub, Director's Cut, GOTY) are rejected unless the query names them;
#   - budget reprints (Greatest Hits, Platinum) are allowed but deprioritised;
#   - region order is --region first, then USA, World, Europe, Japan, Korea; the title closest to the
#     base wins ties;
#   - nothing matching means refuse and list near-misses, never guess.

$script:ROM_ROMAN_NUMERALS = @{ 'i' = '1'; 'ii' = '2'; 'iii' = '3'; 'iv' = '4'; 'v' = '5'; 'vi' = '6'; 'vii' = '7'; 'viii' = '8'; 'ix' = '9'; 'x' = '10' }
$script:ROM_STOP_WORDS = @('the', 'of', 'a', 'an', 'and', 'to', 'in', 'for', 'vs', 'de', 'la')
$script:REDUMP_NEAR_MISS_COUNT = 6

function ConvertTo-RomMatchText {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Text)

    # Accents are dropped (Redump names are ASCII) and doubled vowels collapsed, so Okami finds Ookami. Never 'ii':
    # it is the roman numeral 2.
    $plain = $Text.Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', ''
    return ((($plain -replace '[^A-Za-z0-9]+', ' ').Trim().ToLowerInvariant()) -replace '([aeou])\1+', '$1')
}

function Get-RomTitleTokens {
    # Words of a title, roman numerals turned into digits.
    [CmdletBinding()]
    param([string]$Text)

    $out = @()
    foreach ($token in ((ConvertTo-RomMatchText -Text $Text) -split '\s+')) {
        if (-not $token) { continue }
        if ($script:ROM_ROMAN_NUMERALS.ContainsKey($token)) { $out += $script:ROM_ROMAN_NUMERALS[$token] } else { $out += $token }
    }
    return $out
}

function Get-RomTitleWords {
    # The distinct words of a title without stop words.
    [CmdletBinding()]
    param([string]$Text)

    return @(Get-RomTitleTokens -Text $Text | Where-Object { $script:ROM_STOP_WORDS -notcontains $_ } | Select-Object -Unique)
}

function Get-RedumpRegions {
    # Region codes in a Redump file name's parentheticals.
    [CmdletBinding()]
    param([string]$FileName)

    $regions = @()
    foreach ($match in [regex]::Matches($FileName, '\(([^)]*)\)')) {
        $group = $match.Groups[1].Value.ToLowerInvariant()
        if ($group -match '\b(usa|america)\b') { $regions += 'usa' }
        if ($group -match '\b(europe|europa|pal|uk|england|germany|france|spain|italy|netherlands|sweden|australia)\b') { $regions += 'europe' }
        if ($group -match '\bjapan\b') { $regions += 'japan' }
        if ($group -match '\bkorea\b') { $regions += 'korea' }
        if ($group -match '\bworld\b') { $regions += 'world' }
        if ($group -match '\basia\b') { $regions += 'asia' }
    }
    return @($regions | Select-Object -Unique)
}

function Get-RedumpCandidate {
    # Qualifies one index entry against the query: nothing (reject) or a ranking record, lower keys better. A bare
    # return: a $null would land in the caller's array and crash the ranking when nothing matches.
    [CmdletBinding()]
    param($File, [string[]]$QueryTokens, [string]$NormQuery, [string]$Requested, [string]$PathRx)

    $path = [string]$File.path
    if ($path -notmatch $PathRx -or $path -notmatch $script:ROM_DOWNLOAD_FILE_RX) { return }
    $fileName = Split-Path $path -Leaf
    if ($fileName -match $script:ROM_DEMO_RX) { return }
    $titlePart = ($fileName -replace $script:ROM_DOWNLOAD_FILE_RX, '') -replace '\s*\(.*$', ''
    $normTitle = ConvertTo-RomMatchText -Text $titlePart
    $titleTokens = @(Get-RomTitleWords -Text $titlePart)
    if (@($QueryTokens | Where-Object { $titleTokens -notcontains $_ }).Count -gt 0) { return }
    foreach ($keyword in $script:ROM_EDITION_KW) {
        if ((Test-RomPhrase -NormText $normTitle -Phrase $keyword) -and -not (Test-RomPhrase -NormText $NormQuery -Phrase $keyword)) { return }
    }
    $budget = 0
    foreach ($keyword in $script:ROM_BUDGET_KW) {
        if ((Test-RomPhrase -NormText $normTitle -Phrase $keyword) -and -not (Test-RomPhrase -NormText $NormQuery -Phrase $keyword)) { $budget = 1; break }
    }
    $regions = Get-RedumpRegions -FileName $fileName
    $disc = 1
    $discMatch = [regex]::Match($fileName, '(?i)\(Disc\s*(\d+)\)')
    if ($discMatch.Success) { $disc = [int]$discMatch.Groups[1].Value }
    return [pscustomobject]@{
        File = $File; Index = [int]$File.index; Path = $path; Title = $titlePart.Trim(); Regions = ($regions -join ',')
        RegionRank = (Get-RomRegionRank -Regions $regions -Requested $Requested); Budget = $budget
        Extra = @($titleTokens | Where-Object { $QueryTokens -notcontains $_ }).Count
        Disc = $disc; PathLen = $path.Length; Length = [long]$File.length
    }
}

function Find-RedumpMatch {
    # The ranked candidates for a query: @{ File; Chosen; Reason; Candidates; DiscCount }; File is $null when
    # nothing matches. -PathRx is the console's part of the index.
    [CmdletBinding()]
    param($Index, [string]$Query, [string]$Region, [Parameter(Mandatory)][string]$PathRx)

    $files = @($Index.files)
    $queryTokens = @(Get-RomTitleWords -Text $Query)
    if ($queryTokens.Count -eq 0) { return @{ File = $null; Reason = 'query has no usable words'; Candidates = @() } }
    $normQuery = ConvertTo-RomMatchText -Text $Query
    $requested = Resolve-RomRegion -Region $Region
    $candidates = @(foreach ($file in $files) { Get-RedumpCandidate -File $file -QueryTokens $queryTokens -NormQuery $normQuery -Requested $requested -PathRx $PathRx })
    if ($candidates.Count -eq 0) {
        return @{ File = $null; Reason = "no title in the archive matches '$Query'"; Candidates = @() }
    }
    $ranked = @($candidates | Sort-Object RegionRank, Budget, Extra, Disc, PathLen)
    $best = $ranked[0]
    return @{
        File = $best.File; Chosen = $best; Reason = 'auto-pick'
        Candidates = @($ranked | Select-Object -First $script:REDUMP_NEAR_MISS_COUNT)
        DiscCount = @($ranked | Where-Object { $_.Title -eq $best.Title -and $_.Regions -eq $best.Regions }).Count
    }
}
