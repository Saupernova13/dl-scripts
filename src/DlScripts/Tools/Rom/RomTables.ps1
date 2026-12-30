# The rom tool's tables and the small vocabulary helpers built on them (regions, PS Vita builds).
# One list of each: link selection, the PS2 matcher and the filing code all read these.

# Extensions The Repo serves: archives plus raw disc images. Redump torrent entries are always one of the
# archive formats.
$script:ROM_DOWNLOAD_EXTS = @('7z', 'zip', 'rar', 'iso', 'bin', 'img', 'chd', 'pbp')
$script:ROM_DOWNLOAD_FILE_RX = '\.(' + ($script:ROM_DOWNLOAD_EXTS -join '|') + ')$'

# Used both to find a ROM inside an extracted archive and to recognise a raw download that needs no
# extraction. Everything is reachable from the Repo's platform slugs.
$script:ROM_EXTS = @(
    '.iso', '.bin', '.cue', '.img', '.chd', '.pbp', '.cso', '.gdi', '.cdi',
    '.rvz', '.wbfs', '.gcm', '.nrg', '.mdf', '.ccd',
    '.nds', '.gba', '.gb', '.gbc', '.nes', '.fds', '.sfc', '.smc', '.z64', '.n64', '.v64',
    '.md', '.gen', '.smd', '.32x', '.sms', '.gg',
    '.ws', '.wsc', '.ngp', '.ngc', '.pce', '.vpk', '.adf', '.d88', '.fdi', '.rom', '.dsk'
)

# A sheet names the data tracks of a disc image; neither works without the other.
$script:ROM_SHEET_EXTS = @('.cue', '.gdi', '.ccd', '.mds')
$script:ROM_TRACK_EXTS = @('.bin', '.img', '.iso', '.mdf', '.sub', '.raw', '.wav', '.mp3', '.ogg', '.flac')
# Base names that do not say which game they are: filed flat, the next game's would overwrite them.
$script:ROM_NAMELESS_RX = '(?i)^(track\s*\d+|disc|eboot)$'
# Zip files that are the ROM itself, never unpacked.
$script:ROM_ZIP_FORMATS = @('.vpk')

# One reject list: link selection, the torrent matcher and serial resolution all mean "not the game you asked for".
$script:ROM_DEMO_RX = '(?i)\b(demo|trade\s*demo|beta|proto|prototype|sample|sampler|kiosk|promo|trial|preview|test\s*disc)\b'
# Different content from the base release: only wanted when the query asks for it.
$script:ROM_EDITION_KW = @('fes', 'undub', 'append', 'goty', 'game of the year', 'directors cut', 'director cut',
    'collector', 'collectors', 'deluxe', 'complete', 'premium', 'limited edition')
# Same content, different printing: allowed, but a base release wins.
$script:ROM_BUDGET_KW = @('greatest hits', 'players choice', 'the best', 'platinum', 'not for resale', 'reprint')
# A modified release, preferred against when a clean dump exists.
$script:ROM_HACK_RX = '(?i)(\bhack\b|\bmod\b|\bpatch\b|controllable|-hack)'
$script:ROM_ENGLISH_RX = '(?i)\b(english|undub|undubbed|patched|dub)\b|\(eng\)'

# The Repo publishes most Vita titles twice: [NoNpDrm] for a modded Vita and [Vita3K] repacked for the
# emulator. They are not interchangeable, so the build is chosen explicitly.
$script:VITA_SLUG = 'vita'
$script:VITA_BUILD_EMU = 'emu'
$script:VITA_BUILD_CONSOLE = 'console'
$script:VITA_BUILD_ANY = 'any'
$script:VITA_EMU_RX = '(?i)\bvita\s*3\s*k\b'
$script:VITA_CONSOLE_RX = '(?i)\bno\s*np\s*drm\b|\bmai\s*dump\b'
$script:VITA_BUILD_LABELS = @{ 'emu' = 'Vita3K (emulator)'; 'console' = 'NoNpDrm (console)'; 'any' = 'no preference' }

# Canonical region codes, in the order preferred when the caller did not ask for one.
$script:ROM_REGION_PREFERENCE = @('usa', 'world', 'europe', 'japan', 'korea', 'asia')
$script:ROM_REGION_ALIASES = @(
    @{ Code = 'usa'; Rx = '^(usa|us|ntsc-?u|america|american)$' }
    @{ Code = 'europe'; Rx = '^(europe|eu|pal|uk|england)$' }
    @{ Code = 'japan'; Rx = '^(japan|jp|ntsc-?j|jpn)$' }
    @{ Code = 'world'; Rx = '^(world)$' }
    @{ Code = 'korea'; Rx = '^(korea|kr)$' }
)
# Canonical region -> the region string PCSX2's GameIndex.yaml uses.
$script:PS2_REGION_CODES = @{ 'usa' = 'NTSC-U'; 'europe' = 'PAL'; 'japan' = 'NTSC-J'; 'korea' = 'NTSC-K'; 'world' = 'NTSC-U' }

function Resolve-RomRegion {
    # A --region synonym -> canonical code; '' when absent or unrecognised.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Region)

    $text = ([string]$Region).Trim().ToLowerInvariant()
    foreach ($alias in $script:ROM_REGION_ALIASES) {
        if ($text -and $text -match $alias.Rx) { return $alias.Code }
    }
    return ''
}

function Get-RomRegionRank {
    # 0 when the candidate is in the requested region, then preference order; lower is better.
    [CmdletBinding()]
    [OutputType([int])]
    param([string[]]$Regions, [string]$Requested)

    if ($Requested -and ($Regions -contains $Requested)) { return 0 }
    for ($i = 0; $i -lt $script:ROM_REGION_PREFERENCE.Count; $i++) {
        if ($Regions -contains $script:ROM_REGION_PREFERENCE[$i]) { return $i + 1 }
    }
    return 99
}

function Test-RomPhrase {
    # A whole-phrase match against already normalised text (ConvertTo-RomMatchText).
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$NormText, [string]$Phrase)

    return ($NormText -match ('\b' + [regex]::Escape($Phrase) + '\b'))
}

function Resolve-VitaBuild {
    # A --vita value -> 'emu' | 'console' | 'any'; '' when absent.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Build)

    switch -Regex (([string]$Build).Trim().ToLowerInvariant()) {
        '^(emu|emulator|vita3k|vita-3k|3k)$' { return 'emu' }
        '^(console|hardware|hw|real|handheld|nonpdrm|no-npdrm)$' { return 'console' }
        '^(any|both|either)$' { return 'any' }
    }
    return ''
}

function Get-VitaLinkBuild {
    # The build a filename advertises, '' when it says nothing (never guessed).
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Label)

    if ($Label -match $script:VITA_EMU_RX) { return $script:VITA_BUILD_EMU }
    if ($Label -match $script:VITA_CONSOLE_RX) { return $script:VITA_BUILD_CONSOLE }
    return ''
}

function Get-VitaLinksBuild {
    # The build a set of chosen links represents, '' when unmarked or mixed. Callers act on this, not on the
    # request, because link selection may fall back to the other build.
    [CmdletBinding()]
    [OutputType([string])]
    param([object[]]$Links)

    $builds = @($Links | ForEach-Object { Get-VitaLinkBuild -Label $_.Label } | Where-Object { $_ } | Select-Object -Unique)
    if ($builds.Count -eq 1) { return [string]$builds[0] }
    return ''
}
