# The rom tool's console list and the routing built on it: which console is meant, which folder it files into,
# which Telegram bot serves it, where a request is looked for.

# Where a request is looked for. auto is The Repo first with the NSWTL bots as the fallback, except
# for consoles only the bots carry, which go straight to Telegram.
$script:ROM_SOURCE_RGT = 'rgt'
$script:ROM_SOURCE_TELEGRAM = 'telegram'

# One record per console: Key (canonical name), Aliases (what --platform accepts), Slug (The Repo category, '' when
# The Repo does not carry it), Folder (EmuDeck's roms layout, so emulators and Steam ROM Manager parsers find the
# files) and Bot (built-in NSWTL bot, '' when none). NSWTL rotates bot names, so rom.telegramBots overrides them;
# only PSVita_library_bot has been exercised end to end.
$script:ROM_CONSOLES = @(
    [pscustomobject]@{ Key = 'ps2'; Aliases = @('ps2'); Slug = 'ps2-iso'; Folder = 'ps2'; Bot = 'PS2_libr_bot' }
    [pscustomobject]@{ Key = 'psx'; Aliases = @('ps1', 'psx'); Slug = 'psx-iso'; Folder = 'psx'; Bot = 'PSX_library_bot' }
    [pscustomobject]@{ Key = 'psp'; Aliases = @('psp'); Slug = 'psp'; Folder = 'psp'; Bot = 'PSP_libr_bot' }
    [pscustomobject]@{ Key = 'eboot'; Aliases = @('eboot'); Slug = 'psx2psp-eboots'; Folder = 'psp'; Bot = '' }
    [pscustomobject]@{ Key = 'vita'; Aliases = @('vita'); Slug = 'vita'; Folder = 'psvita'; Bot = 'PSVita_library_bot' }
    [pscustomobject]@{ Key = 'n64'; Aliases = @('n64'); Slug = 'n64-roms'; Folder = 'n64'; Bot = '' }
    [pscustomobject]@{ Key = 'gamecube'; Aliases = @('gamecube', 'gc'); Slug = 'gamecube'; Folder = 'gc'; Bot = 'Gamecube_library_bot' }
    [pscustomobject]@{ Key = 'wii'; Aliases = @('wii'); Slug = 'wii-iso'; Folder = 'wii'; Bot = 'Wii_library_bot' }
    [pscustomobject]@{ Key = 'nds'; Aliases = @('nds', 'ds'); Slug = 'nds-roms'; Folder = 'nds'; Bot = 'NDS_library_bot' }
    [pscustomobject]@{ Key = 'gba'; Aliases = @('gba'); Slug = 'gba-roms'; Folder = 'gba'; Bot = '' }
    [pscustomobject]@{ Key = 'snes'; Aliases = @('snes'); Slug = 'snes-rom'; Folder = 'snes'; Bot = '' }
    [pscustomobject]@{ Key = 'nes'; Aliases = @('nes'); Slug = 'nes-roms'; Folder = 'nes'; Bot = '' }
    [pscustomobject]@{ Key = 'fds'; Aliases = @('fds'); Slug = 'famicom_disk_system'; Folder = 'fds'; Bot = '' }
    [pscustomobject]@{ Key = 'gbc'; Aliases = @('gbc'); Slug = 'gameboy-color-roms'; Folder = 'gbc'; Bot = '' }
    [pscustomobject]@{ Key = 'gb'; Aliases = @('gb'); Slug = 'gameboy-roms'; Folder = 'gb'; Bot = '' }
    [pscustomobject]@{ Key = 'dreamcast'; Aliases = @('dreamcast', 'dc'); Slug = 'dc-iso'; Folder = 'dreamcast'; Bot = 'Dreamcast_library_bot' }
    [pscustomobject]@{ Key = 'saturn'; Aliases = @('saturn'); Slug = 'sega_saturn_isos'; Folder = 'saturn'; Bot = '' }
    [pscustomobject]@{ Key = 'segacd'; Aliases = @('segacd'); Slug = 'sega_cd_isos'; Folder = 'segacd'; Bot = '' }
    [pscustomobject]@{ Key = 'genesis'; Aliases = @('genesis', 'megadrive'); Slug = 'sega_genesis_roms'; Folder = 'genesis'; Bot = '' }
    [pscustomobject]@{ Key = '32x'; Aliases = @('32x'); Slug = 'sega_32x_roms'; Folder = 'sega32x'; Bot = '' }
    [pscustomobject]@{ Key = 'sms'; Aliases = @('sms', 'mastersystem'); Slug = 'sms_roms'; Folder = 'mastersystem'; Bot = '' }
    [pscustomobject]@{ Key = 'gamegear'; Aliases = @('gamegear', 'gg'); Slug = 'game-gear'; Folder = 'gamegear'; Bot = '' }
    [pscustomobject]@{ Key = 'pico'; Aliases = @('pico'); Slug = 'sega-pico'; Folder = 'segapico'; Bot = '' }
    [pscustomobject]@{ Key = '3do'; Aliases = @('3do'); Slug = '3do-iso'; Folder = '3do'; Bot = '' }
    [pscustomobject]@{ Key = 'amiga'; Aliases = @('amiga'); Slug = 'amiga'; Folder = 'amiga'; Bot = '' }
    [pscustomobject]@{ Key = 'arcade'; Aliases = @('arcade'); Slug = 'arcade'; Folder = 'arcade'; Bot = '' }
    [pscustomobject]@{ Key = 'msx'; Aliases = @('msx'); Slug = 'msx-roms'; Folder = 'msx'; Bot = '' }
    [pscustomobject]@{ Key = 'dos'; Aliases = @('msdos', 'dos'); Slug = 'msdos'; Folder = 'dos'; Bot = '' }
    [pscustomobject]@{ Key = 'windows'; Aliases = @('windows'); Slug = 'windows'; Folder = 'windows'; Bot = '' }
    [pscustomobject]@{ Key = 'scummvm'; Aliases = @('scummvm'); Slug = 'scummvm'; Folder = 'scummvm'; Bot = '' }
    [pscustomobject]@{ Key = 'neogeocd'; Aliases = @('neogeocd'); Slug = 'neo-geo-cd'; Folder = 'neocd'; Bot = '' }
    [pscustomobject]@{ Key = 'ngp'; Aliases = @('ngp', 'ngpc'); Slug = 'neo-geo-pocket'; Folder = 'ngp'; Bot = '' }
    [pscustomobject]@{ Key = 'pc88'; Aliases = @('pc88'); Slug = 'pc-88'; Folder = 'pc88'; Bot = '' }
    [pscustomobject]@{ Key = 'pc98'; Aliases = @('pc98'); Slug = 'pc-98'; Folder = 'pc98'; Bot = '' }
    [pscustomobject]@{ Key = 'pcfx'; Aliases = @('pcfx'); Slug = 'pc-fx'; Folder = 'pcfx'; Bot = '' }
    [pscustomobject]@{ Key = 'tg16'; Aliases = @('tg16', 'pcengine'); Slug = 'turbografx-16'; Folder = 'tg16'; Bot = '' }
    [pscustomobject]@{ Key = 'tgcd'; Aliases = @('tgcd'); Slug = 'turbografx-cd'; Folder = 'tg16cd'; Bot = '' }
    [pscustomobject]@{ Key = 'wonderswan'; Aliases = @('wonderswan', 'ws'); Slug = 'wonderswan'; Folder = 'wonderswan'; Bot = '' }
    [pscustomobject]@{ Key = 'switch'; Aliases = @('switch', 'nsw', 'ns'); Slug = ''; Folder = 'switch'; Bot = 'Switch_library_bot' }
    [pscustomobject]@{ Key = '3ds'; Aliases = @('3ds', 'n3ds'); Slug = ''; Folder = 'n3ds'; Bot = 'N3DS_library_bot' }
    [pscustomobject]@{ Key = 'ps3'; Aliases = @('ps3'); Slug = ''; Folder = 'ps3'; Bot = 'PS3_libr_bot' }
    [pscustomobject]@{ Key = 'ps4'; Aliases = @('ps4'); Slug = ''; Folder = 'ps4'; Bot = 'PS4_libr_bot' }
    [pscustomobject]@{ Key = 'ps5'; Aliases = @('ps5'); Slug = ''; Folder = 'ps5'; Bot = 'PS5_libr_bot' }
    [pscustomobject]@{ Key = 'xbox360'; Aliases = @('xbox360', 'x360'); Slug = ''; Folder = 'xbox360'; Bot = 'Xbox360_library_bot' }
    [pscustomobject]@{ Key = 'xbox'; Aliases = @('xbox'); Slug = ''; Folder = 'xbox'; Bot = 'Xbox_library_bot' }
    [pscustomobject]@{ Key = 'wiiu'; Aliases = @('wiiu'); Slug = ''; Folder = 'wiiu'; Bot = 'Wii_library_bot' }
)

function Get-RomConsole {
    # The record of a --platform value or a Repo slug; nothing when there is none.
    [CmdletBinding(DefaultParameterSetName = 'Platform')]
    param(
        [Parameter(ParameterSetName = 'Platform')][string]$Platform,
        [Parameter(ParameterSetName = 'Slug')][string]$Slug
    )

    if ($PSCmdlet.ParameterSetName -eq 'Slug') {
        if ($Slug) { $script:ROM_CONSOLES | Where-Object { $_.Slug -eq $Slug } }
        return
    }
    $name = ([string]$Platform).Trim().ToLowerInvariant()
    if ($name) { $script:ROM_CONSOLES | Where-Object { $_.Aliases -contains $name } }
}

function Get-RomPlatformSlug {
    # The Repo category slug for a --platform value, '' when The Repo has none (Telegram-only consoles).
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Platform)

    $console = Get-RomConsole -Platform $Platform
    if ($console) { return [string]$console.Slug }
    return ''
}

function Get-RomFolder {
    # The console folder for a Repo slug, else for the platform, else the platform as typed, else 'roms'.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Slug, [string]$Platform)

    $console = Get-RomConsole -Slug $Slug
    if (-not $console) { $console = Get-RomConsole -Platform $Platform }
    if ($console) {
        return [string]$console.Folder
    }
    if ($Platform) {
        return $Platform.ToLowerInvariant()
    }
    return 'roms'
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
            $console = Get-RomConsole -Platform $pair.Name
            if (-not $console -or $console.Key -ne $Key) { continue }
            $name = $pair.Value.Trim().TrimStart('@')
            if ($name) { return $name }
        }
    }
    $own = $script:ROM_CONSOLES | Where-Object { $_.Key -eq $Key }
    if ($own) {
        return [string]$own.Bot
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
        $Overrides = $null,
        [bool]$FallbackEnabled = $true
    )

    $plan = [pscustomobject]@{
        Source = $Source; Primary = $script:ROM_SOURCE_RGT; Fallback = $false; FallbackSkip = ''
        TgKey = $null; Bot = ''; Folder = ''; Error = ''
    }
    $console = Get-RomConsole -Platform $Platform
    # Only a console with a built-in bot is served by Telegram.
    $key = $null
    if ($console -and $console.Bot) {
        $key = $console.Key
        $plan.Folder = $console.Folder
    }
    $bot = if ($key) { Get-RomBotName -Key $key -Overrides $Overrides } else { '' }
    $plan.TgKey = $key
    $plan.Bot = $bot
    $telegramOnly = ($key -and -not $console.Slug)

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
