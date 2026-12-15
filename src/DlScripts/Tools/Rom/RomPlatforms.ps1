# The rom tool's platform and source tables, and the routing built on them: which console is
# meant, which folder it files into, which Telegram bot serves it, where a request is looked for.
#
# Folder names follow EmuDeck's roms layout so emulators and Steam ROM Manager parsers both find
# the files (PS1 -> 'psx', etc.).

# Repo category slug -> on-disk console folder.
$script:ROM_SLUG_FOLDERS = @{
    'ps2-iso' = 'ps2'
    'psx-iso' = 'psx'
    'psp' = 'psp'
    'psx2psp-eboots' = 'psp'
    'vita' = 'psvita'
    'n64-roms' = 'n64'
    'gamecube' = 'gc'
    'wii-iso' = 'wii'
    'nds-roms' = 'nds'
    'gba-roms' = 'gba'
    'snes-rom' = 'snes'
    'nes-roms' = 'nes'
    'famicom_disk_system' = 'fds'
    'gameboy-color-roms' = 'gbc'
    'gameboy-roms' = 'gb'
    'dc-iso' = 'dreamcast'
    'sega_saturn_isos' = 'saturn'
    'sega_cd_isos' = 'segacd'
    'sega_genesis_roms' = 'genesis'
    'sega_32x_roms' = 'sega32x'
    'sms_roms' = 'mastersystem'
    'game-gear' = 'gamegear'
    'sega-pico' = 'segapico'
    '3do-iso' = '3do'
    'amiga' = 'amiga'
    'arcade' = 'arcade'
    'msx-roms' = 'msx'
    'msdos' = 'dos'
    'windows' = 'windows'
    'scummvm' = 'scummvm'
    'neo-geo-cd' = 'neocd'
    'neo-geo-pocket' = 'ngp'
    'pc-88' = 'pc88'
    'pc-98' = 'pc98'
    'pc-fx' = 'pcfx'
    'turbografx-16' = 'tg16'
    'turbografx-cd' = 'tg16cd'
    'wonderswan' = 'wonderswan'
}

# Where a request is looked for. auto is The Repo first with the NSWTL bots as the fallback, except
# for consoles only the bots carry, which go straight to Telegram.
$script:ROM_SOURCE_RGT = 'rgt'
$script:ROM_SOURCE_TELEGRAM = 'telegram'

# Platform alias -> canonical key, for every console some NSWTL bot serves. The key names the bot
# and the ROM folder. The '-iso' / '-roms' spellings are Repo category slugs, so a fallback that
# only has the resolved slug in hand still finds its bot.
$script:ROM_TELEGRAM_ALIASES = @{
    'switch' = 'switch'; 'nsw' = 'switch'; 'ns' = 'switch'
    '3ds' = '3ds'; 'n3ds' = '3ds'
    'ps3' = 'ps3'; 'ps4' = 'ps4'; 'ps5' = 'ps5'
    'xbox360' = 'xbox360'; 'x360' = 'xbox360'
    'xbox' = 'xbox'
    'wiiu' = 'wiiu'
    'ps2' = 'ps2'; 'ps2-iso' = 'ps2'
    'ps1' = 'psx'; 'psx' = 'psx'; 'psx-iso' = 'psx'
    'psp' = 'psp'
    'vita' = 'vita'
    'nds' = 'nds'; 'ds' = 'nds'; 'nds-roms' = 'nds'
    'wii' = 'wii'; 'wii-iso' = 'wii'
    'gamecube' = 'gamecube'; 'gc' = 'gamecube'; 'gcn-iso' = 'gamecube'
    'dreamcast' = 'dreamcast'; 'dc' = 'dreamcast'; 'dc-iso' = 'dreamcast'
}

# Canonical key -> on-disk console folder.
$script:ROM_TELEGRAM_FOLDERS = @{
    'switch' = 'switch'; '3ds' = 'n3ds'; 'ps3' = 'ps3'; 'ps4' = 'ps4'; 'ps5' = 'ps5'
    'xbox360' = 'xbox360'; 'xbox' = 'xbox'; 'wiiu' = 'wiiu'
    'ps2' = 'ps2'; 'psx' = 'psx'; 'psp' = 'psp'; 'vita' = 'psvita'; 'nds' = 'nds'
    'wii' = 'wii'; 'gamecube' = 'gc'; 'dreamcast' = 'dreamcast'
}

# Consoles The Repo does not carry: 'auto' sends these straight to Telegram.
$script:ROM_TELEGRAM_ONLY = @('switch', '3ds', 'ps3', 'ps4', 'ps5', 'xbox360', 'xbox', 'wiiu')

# Canonical key -> bot username. NSWTL rotates these, so rom.telegramBots overrides any entry and
# a missing key falls back to this table. Only PSVita_library_bot has been exercised end to end.
$script:ROM_TELEGRAM_BOTS = @{
    'switch' = 'Switch_library_bot'; '3ds' = 'N3DS_library_bot'; 'nds' = 'NDS_library_bot'
    'psx' = 'PSX_library_bot'; 'ps2' = 'PS2_libr_bot'; 'ps3' = 'PS3_libr_bot'
    'ps4' = 'PS4_libr_bot'; 'ps5' = 'PS5_libr_bot'; 'psp' = 'PSP_libr_bot'
    'vita' = 'PSVita_library_bot'; 'wii' = 'Wii_library_bot'; 'wiiu' = 'Wii_library_bot'
    'gamecube' = 'Gamecube_library_bot'; 'dreamcast' = 'Dreamcast_library_bot'
    'xbox360' = 'Xbox360_library_bot'; 'xbox' = 'Xbox_library_bot'
}

function Get-RomPlatformSlug {
    # The Repo category slug for a --platform value, '' when The Repo has none (Telegram-only consoles).
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Platform)

    if (-not $Platform) {
        return ''
    }
    return (Get-RgtPlatformSlug -Alias $Platform)
}

function Get-RomFolder {
    # The console folder for a Repo slug, else for a Telegram key, else the platform as typed, else 'roms'.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Slug, [string]$Platform)

    if ($Slug -and $script:ROM_SLUG_FOLDERS.ContainsKey($Slug)) {
        return [string]$script:ROM_SLUG_FOLDERS[$Slug]
    }
    $key = Resolve-RomTelegramKey -Platform $Platform
    if ($key) {
        return [string]$script:ROM_TELEGRAM_FOLDERS[$key]
    }
    if ($Platform) {
        return $Platform.ToLowerInvariant()
    }
    return 'roms'
}

function Resolve-RomTelegramKey {
    # --platform (or a Repo slug) -> canonical Telegram key, $null when no bot serves it.
    [CmdletBinding()]
    param([string]$Platform)

    $key = ([string]$Platform).Trim().ToLowerInvariant()
    if ($key -and $script:ROM_TELEGRAM_ALIASES.ContainsKey($key)) {
        return [string]$script:ROM_TELEGRAM_ALIASES[$key]
    }
    return $null
}

function Get-RomBotName {
    # The bot for a platform key: rom.telegramBots wins (its keys may be any platform alias, its values a
    # username with or without the @), the built-in table fills any gap.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Key, $Overrides = $null)

    if (-not $Key) {
        return ''
    }
    if ($null -ne $Overrides) {
        $pairs = if ($Overrides -is [System.Collections.IDictionary]) {
            @($Overrides.GetEnumerator() | ForEach-Object { @{ Name = [string]$_.Key; Value = [string]$_.Value } })
        } else {
            @($Overrides.PSObject.Properties | ForEach-Object { @{ Name = [string]$_.Name; Value = [string]$_.Value } })
        }
        foreach ($pair in $pairs) {
            if ((Resolve-RomTelegramKey -Platform $pair.Name) -ne $Key) { continue }
            $name = $pair.Value.Trim().TrimStart('@')
            if ($name) { return $name }
        }
    }
    if ($script:ROM_TELEGRAM_BOTS.ContainsKey($Key)) {
        return [string]$script:ROM_TELEGRAM_BOTS[$Key]
    }
    return ''
}

function Resolve-RomSourcePlan {
    <#
    .SYNOPSIS
    Decides where a request goes, from the source, the platform and the config; pure, no network.
    .DESCRIPTION
    Returns Primary ('rgt' or 'telegram'), Fallback ($true when a failed Repo run is retried on
    Telegram), FallbackSkip (why not), TgKey, Bot, Folder and Error (set when the request cannot be
    served as asked).
    #>
    [CmdletBinding()]
    param(
        [string]$Source = 'auto',
        [string]$Platform = '',
        [string]$ResolvedSlug = '',
        $Overrides = $null,
        [bool]$FallbackEnabled = $true
    )

    $plan = [pscustomobject]@{
        Source = $Source; Primary = $script:ROM_SOURCE_RGT; Fallback = $false; FallbackSkip = ''
        TgKey = $null; Bot = ''; Folder = ''; Error = ''
    }
    $key = Resolve-RomTelegramKey -Platform $Platform
    if (-not $key) {
        $key = Resolve-RomTelegramKey -Platform $ResolvedSlug
    }
    $bot = if ($key) { Get-RomBotName -Key $key -Overrides $Overrides } else { '' }
    $plan.TgKey = $key
    $plan.Bot = $bot
    $plan.Folder = if ($key) { [string]$script:ROM_TELEGRAM_FOLDERS[$key] } else { '' }
    $telegramOnly = ($key -and ($script:ROM_TELEGRAM_ONLY -contains $key))

    switch ($Source) {
        'telegram' {
            $plan.Primary = $script:ROM_SOURCE_TELEGRAM
            if (-not $key) { $plan.Error = "--source telegram needs --platform naming a console with a bot (got '$Platform')." }
            elseif (-not $bot) { $plan.Error = "No Telegram bot is configured for '$key' (set rom.telegramBots)." }
        }
        'rgt' {
            if ($telegramOnly) { $plan.Error = "'$Platform' is only served by the Telegram bots: use --source telegram (or leave --source on auto)." }
        }
        default {
            if ($telegramOnly) {
                $plan.Primary = $script:ROM_SOURCE_TELEGRAM
                if (-not $bot) { $plan.Error = "No Telegram bot is configured for '$key' (set rom.telegramBots)." }
            } elseif (-not $FallbackEnabled) {
                $plan.FallbackSkip = 'disabled'
            } elseif (-not $key) {
                $plan.FallbackSkip = $(if ($Platform) { 'no-bot' } else { 'no-platform' })
            } elseif (-not $bot) {
                $plan.FallbackSkip = 'no-bot'
            } else {
                $plan.Fallback = $true
            }
        }
    }
    return $plan
}
