# Resolves an installed PS2 game's title to its serial via PCSX2's GameIndex.yaml (the source dlps2tex uses), so
# the result can name the exact version to fetch HD textures for.

$script:PS2_GAMEDB_CACHE = 'ps2-gamedb.json'

function Get-Ps2GameIndexPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $configured = [string](Get-DlConfig -Section 'rom').ps2GameIndexPath
    if ($configured -and (Test-Path -LiteralPath $configured)) { return $configured }
    $roaming = Get-RomRoamingRoot
    # The Linux AppImage keeps GameIndex.yaml inside the image and only populates resources/ once it has run,
    # so a miss is normal there: the caller then matches on title.
    $candidates = if (Test-DlWindows) {
        @(Join-Path $roaming 'EmuDeck\Emulators\PCSX2-Qt\resources\GameIndex.yaml')
    } else {
        @((Join-Path $roaming 'PCSX2/resources/GameIndex.yaml'), (Join-Path (Get-DlHomeDir) '.var/app/net.pcsx2.PCSX2/config/PCSX2/resources/GameIndex.yaml'))
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    return ''
}

function Import-Ps2GameDb {
    # GameIndex.yaml as [{Serial; Name; NameEn; Region}], cached as JSON keyed by the source's write time so the
    # 2.7 MB parse happens at most once per update.
    [CmdletBinding()]
    param([string]$IndexPath)

    if (-not $IndexPath -or -not (Test-Path -LiteralPath $IndexPath)) { return @() }
    $cache = Join-Path (Join-Path (Get-DlDataRoot) 'cache') $script:PS2_GAMEDB_CACHE
    $ticks = (Get-Item -LiteralPath $IndexPath).LastWriteTimeUtc.Ticks
    if (Test-Path -LiteralPath $cache) {
        try {
            $cached = Read-DlTextFile -Path $cache | ConvertFrom-Json
            if ([long]$cached.srcTicks -eq $ticks) { return @($cached.entries) }
        } catch {
            Write-DlLog -Level DEBUG -Message 'PS2 game database cache unreadable; rebuilding'
        }
    }
    $entries = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in [System.IO.File]::ReadLines($IndexPath)) {
        $serial = [regex]::Match($line, '^([A-Z]{4}-\d{5}):\s*$')
        if ($serial.Success) {
            if ($current) { $entries.Add([pscustomobject]$current) }
            $current = @{ Serial = $serial.Groups[1].Value; Name = ''; NameEn = ''; Region = '' }
            continue
        }
        if (-not $current) { continue }
        $field = [regex]::Match($line, '^\s{2}([a-zA-Z\-]+):\s*"?([^"]*?)"?\s*$')
        if (-not $field.Success) { continue }
        switch ($field.Groups[1].Value) {
            'name' { $current.Name = $field.Groups[2].Value }
            'name-en' { $current.NameEn = $field.Groups[2].Value }
            'region' { $current.Region = $field.Groups[2].Value }
        }
    }
    if ($current) { $entries.Add([pscustomobject]$current) }
    $all = $entries.ToArray()
    try {
        Write-DlTextFile -Path $cache -Content (ConvertTo-Json -InputObject @{ srcTicks = $ticks; entries = $all } -Depth 5 -Compress)
    } catch {
        Write-DlLog -Level DEBUG -Message "Could not cache the PS2 game database: $($_.Exception.Message)"
    }
    return $all
}

function Get-Ps2TitleScore {
    [CmdletBinding()]
    [OutputType([int])]
    param([string]$Candidate, [string]$NormQuery, [string[]]$QueryTokens)

    if (-not $Candidate) { return 0 }
    $normal = ConvertTo-RomMatchText -Text $Candidate
    if ($normal -eq $NormQuery) { return 1000 }
    if ($normal.StartsWith("$NormQuery ")) { return 700 }
    if ($normal -like "* $NormQuery *") { return 500 }
    if ($normal.Contains($NormQuery)) { return 300 }
    if ($QueryTokens.Count -gt 0) {
        $tokens = @(Get-RomTitleWords -Text $Candidate)
        if (@($QueryTokens | Where-Object { $tokens -notcontains $_ }).Count -eq 0) { return 200 }
    }
    return 0
}

function Resolve-Ps2Serial {
    # The GameIndex entry for a title and region, strongly preferring the region actually downloaded; $null when none fits.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Title, [string]$Region)

    $path = Get-Ps2GameIndexPath
    if (-not $path) { return $null }
    $database = @(Import-Ps2GameDb -IndexPath $path)
    if ($database.Count -eq 0) { return $null }
    if ($Title -match '^[A-Z]{4}-\d{5}$') {
        $exact = $database | Where-Object { $_.Serial -eq $Title } | Select-Object -First 1
        if ($exact) { return $exact }
    }
    $canonical = Resolve-RomRegion -Region $Region
    $regionCode = if ($canonical -and $script:PS2_REGION_CODES.ContainsKey($canonical)) { $script:PS2_REGION_CODES[$canonical] } else { '' }
    $normQuery = ConvertTo-RomMatchText -Text $Title
    $tokens = @(Get-RomTitleWords -Text $Title)
    $best = $null
    $bestScore = 0
    foreach ($entry in $database) {
        $score = [Math]::Max((Get-Ps2TitleScore -Candidate $entry.Name -NormQuery $normQuery -QueryTokens $tokens), (Get-Ps2TitleScore -Candidate $entry.NameEn -NormQuery $normQuery -QueryTokens $tokens))
        if ($score -le 0) { continue }
        if ($regionCode -and $entry.Region -eq $regionCode) { $score += 500 }
        elseif ($entry.Region -eq 'NTSC-U') { $score += 30 }
        elseif ($entry.Region -eq 'PAL') { $score += 20 }
        elseif ($entry.Region -eq 'NTSC-J') { $score += 10 }
        if (($entry.Name -match $script:ROM_DEMO_RX) -or ($entry.NameEn -match $script:ROM_DEMO_RX)) { $score -= 500 }
        if ($score -gt $bestScore) { $bestScore = $score; $best = $entry }
    }
    return $best
}

function Get-Ps2Handoff {
    # The machine-readable line naming the version just installed, so dlps2tex fetches the matching textures.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Title, [string]$Region)

    $serial = $null
    try { $serial = Resolve-Ps2Serial -Title $Title -Region $Region } catch { Write-DlLog -Level DEBUG -Message "Serial lookup failed: $($_.Exception.Message)" }
    $name = if ($serial) { $serial.Serial } else { $Title }
    $code = if ($serial) { $serial.Serial } else { '' }
    return "[HANDOFF] platform=ps2 serial=$code title=""$Title"" texturecmd=dlps2tex ""$name"""
}
