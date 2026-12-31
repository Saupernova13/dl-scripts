# dl rom: a ROM from The Repo (retrogametalk.com), the PS2 Redump archive torrent, the Wii Redump set on archive.org
# or an NSWTL Telegram bot, installed into the console's folder of the ROM library and added to Steam. Behaviour is
# in docs/tools/rom.md.

Register-DlConfigDefaults -Section 'rom' -Values @{
    maxResults = 10
    vitaBuild = 'emu'
    steamSync = $true
    srmExe = ''
    srmWrapperCmd = ''
    srmRestartSteam = 'auto'
    srmEnableParser = $true
    srmDeferInGameMode = $true
    srmReturnToGameMode = $true
    srmAutoSwitchSession = $true
    ps2TorrentEnabled = $true
    ps2TorrentPath = ''
    ps2TorrentTimeoutSec = 14400
    ps2GameIndexPath = ''
    telegramBots = [pscustomobject]@{}
    telegramBotPassword = ''
    telegramFallback = $true
    telegramReplyTimeoutSec = 30
    telegramMinSendGapSec = 3
    telegramMaxPages = 4
    telegramTorrentTimeoutSec = 86400
    telegramStallTimeoutSec = 3600
}

function New-RomRequest {
    # Everything the command decides before it asks a source: platform, region, Vita build, source plan, library root.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [string]$Platform,
        [string]$Region,
        [string]$Vita,
        [string]$Source,
        [string]$Sort,
        [string]$Dest,
        [switch]$NoExtract,
        [switch]$NoSteam,
        [string]$To
    )

    $config = Get-DlConfig -Section 'rom'
    $platformName = $Platform
    $vitaBuild = Resolve-VitaBuild -Build $(if ($Vita) { $Vita } else { [string]$config.vitaBuild })
    # --vita without --platform means the Vita catalogue.
    if (-not $platformName -and $Vita) { $platformName = $script:VITA_SLUG }
    if ($To) {
        Assert-RomPs5Request -Platform $platformName -Source $Source -Dest $Dest -NoExtract:$NoExtract
        $Source = $script:ROM_SOURCE_TELEGRAM
    }
    $slug = Get-RomPlatformSlug -Platform $platformName
    $plan = Resolve-RomSourcePlan -Source $Source -Platform $platformName -Overrides $config.telegramBots -FallbackEnabled ([bool]$config.telegramFallback)
    if ($plan.Error) { throw (New-DlUsageError -Message $plan.Error) }
    if ($plan.Primary -eq $script:ROM_SOURCE_TELEGRAM -and $plan.TgKey -eq 'vita' -and $vitaBuild -eq $script:VITA_BUILD_EMU -and $Vita) {
        Write-DlLog -Level WARN -Message '--vita emu: the Telegram bot only serves NoNpDrm (console) builds; taking that anyway.'
    }
    return [pscustomobject]@{
        Query = $Query; Platform = $platformName; Slug = $slug; Region = $Region; VitaBuild = $vitaBuild; Source = $Source; Sort = $Sort
        Plan = $plan; Root = $(if ($To) { '' } else { Get-RomRoot -Override $Dest }); MaxResults = [int]$config.maxResults
        NoExtract = [bool]$NoExtract; NoSteam = [bool]$NoSteam; To = $To
    }
}

function Assert-RomPs5Request {
    # --to ps5 takes a console with a PS5 rule, from its Telegram bot, and files by those rules only.
    [CmdletBinding()]
    param([string]$Platform, [string]$Source, [string]$Dest, [switch]$NoExtract)

    $console = Get-RomConsole -Platform $Platform
    $folder = if ($console -and $console.Bot) { [string]$console.Folder } else { '' }
    $usable = "--platform $($script:ROM_PS5_RULES.Keys -join ', ')"
    $problem = if (-not $Platform) { "--to ps5 needs $usable." }
    elseif (-not $folder -or -not $script:ROM_PS5_RULES.Contains($folder)) { "--to ps5 cannot take '$Platform'; use $usable." }
    elseif ($Source -eq $script:ROM_SOURCE_RGT) { '--to ps5 downloads from the Telegram bots only: leave --source out.' }
    elseif ($Dest) { '--to ps5 files by its own folders: leave --dest out.' }
    elseif ($NoExtract) { '--to ps5 cannot take --no-extract.' }
    if ($problem) { throw (New-DlUsageError -Message $problem) }
}

function Get-RomListResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request, [Parameter(Mandatory)]$Found)

    $index = 0
    $items = @(foreach ($option in $Found.Options) {
            $index++
            [pscustomobject]@{
                index = $index; source = $option.source; title = $option.title; detail = $option.detail; picked = $option.picked
                label = "[$index] $($option.title) | $($option.detail)" + $(if ($option.picked) { ' <- chosen without --pick' } else { '' })
            }
        })
    # The numbering depends on the source and the ranking, so the pick must repeat what chose them.
    $flags = ''
    if ($Request.Platform) { $flags += " --platform $($Request.Platform)" }
    if ($Request.Region) { $flags += " --region $($Request.Region)" }
    if ($Request.Source -and $Request.Source -ne 'auto' -and -not $Request.To) { $flags += " --source $($Request.Source)" }
    $destination = $Request.Root
    if ($Request.To) {
        $destination = Get-RomPs5Destination -Platform $Request.Plan.Folder
        $flags += " --to $($Request.To)"
    }
    $message = "$($items.Count) option(s) from $($Found.Name). Download one with: dl rom ""$($Request.Query)""$flags --pick <n>"
    return (New-DlResult -Tool 'rom' -Status listed -Title $Request.Query -Message $message -Data @{ items = $items; source = $Found.Name; destination = $destination })
}

function Get-RomStartedResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)]$Request)

    $data = @{ jobId = $Job.id; source = $Job.state.kind; platform = $Job.state.platform; destination = $Job.destination }
    return (New-DlResult -Tool 'rom' -Status started -Title $Job.title -Message "Check: dl status $($Job.id)" -Data $data)
}

function Invoke-DlRom {
    <#
    .SYNOPSIS
    Finds a ROM and downloads it in the background, then installs it into the console's folder and adds it to Steam.
    .DESCRIPTION
    Sources are tried in order: The Repo (retrogametalk.com); for PS2 the Redump archive torrent and for Wii
    the Redump set on archive.org when The Repo has nothing; then the console's Telegram bot (log in once with
    dl telegram login). The Telegram-only consoles (Switch, 3DS, PS3, PS4, PS5, Xbox 360, Xbox, Wii U) go straight to their bot. The download
    runs as a job: check it with dl status <id>, resume it with dl resume <id>; the same command again while its job is unfinished returns
    that job. --list shows the numbered
    options of the first source that has any and downloads nothing; --pick <n> takes one. A game already
    installed is reported as up to date. With --to ps5 a jailbroken PS5 downloads the Telegram bot's torrent itself,
    installs or files the game and deletes the download; nothing but the .torrent passes through this computer.
    .PARAMETER Query
    The game's title.
    .PARAMETER Platform
    The console: it narrows the search and picks the folder to install into. Without it the console is read from the result.
    .PARAMETER Region
    Prefer a region.
    .PARAMETER Vita
    PS Vita only: emu (Vita3K, kept zipped), console (NoNpDrm, for a real Vita) or any. Without --platform it implies the Vita catalogue.
    .PARAMETER Source
    auto (The Repo first, the console's Telegram bot as the fallback), rgt (The Repo only) or telegram (the bot only; needs --platform).
    .PARAMETER Sort
    The order of The Repo's search results.
    .PARAMETER List
    Show the numbered options and download nothing.
    .PARAMETER Pick
    Download this option from the --list numbering instead of the default.
    .PARAMETER Dest
    The ROM library root to install under; the default is destinations.rom, EmuDeck's roms folder or the drive registry's choice.
    .PARAMETER NoExtract
    Keep the downloaded archive; do not unpack or install it.
    .PARAMETER NoSteam
    Skip the Steam step this run.
    .PARAMETER To
    ps5: the PS5 downloads and installs it. Needs --platform (ps4, ps5, ps3, switch, ps2, psp, gc or wii) and the PS5Tools module.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query,
        [ValidateSet('ps2', 'ps1', 'psx', 'psp', 'eboot', 'vita', 'n64', 'gamecube', 'gc', 'wii', 'wiiu', 'nds', 'ds', 'gba', 'snes', 'nes', 'fds', 'gbc', 'gb',
            'dreamcast', 'dc', 'saturn', 'segacd', 'genesis', 'megadrive', '32x', 'sms', 'mastersystem', 'gamegear', 'gg', 'pico', '3do', 'amiga', 'arcade',
            'msx', 'msdos', 'dos', 'windows', 'scummvm', 'neogeocd', 'ngp', 'ngpc', 'pc88', 'pc98', 'pcfx', 'tg16', 'pcengine', 'tgcd', 'wonderswan', 'ws',
            'switch', 'nsw', 'ns', '3ds', 'n3ds', 'ps3', 'ps4', 'ps5', 'xbox360', 'x360', 'xbox')][string]$Platform,
        [ValidateSet('usa', 'europe', 'japan', 'world', 'korea')][string]$Region,
        [ValidateSet('emu', 'console', 'any')][string]$Vita,
        [ValidateSet('auto', 'rgt', 'telegram')][string]$Source = 'auto',
        [string]$Sort,
        [switch]$List,
        [int]$Pick,
        [string]$Dest,
        [switch]$NoExtract,
        [switch]$NoSteam,
        [ValidateSet('ps5')][string]$To
    )

    $text = $Query.Trim()
    $request = New-RomRequest -Query $text -Platform $Platform -Region $Region -Vita $Vita -Source $Source -Sort $Sort -Dest $Dest -NoExtract:$NoExtract -NoSteam:$NoSteam -To $To
    $picked = $PSBoundParameters.ContainsKey('Pick')
    $lastError = ''
    # Not $source: that is the --source parameter.
    foreach ($romSource in @(Get-RomSourcesFor -Request $request)) {
        $found = Get-RomSourceOption -Source $romSource -Request $request -All:($List -or $picked)
        if ($found.Error) { $lastError = $found.Error; continue }
        if (@($found.Options).Count -eq 0) { continue }
        if ($List) { return (Get-RomListResult -Request $request -Found $found) }
        $option = $null
        if ($picked) {
            if ($Pick -lt 1 -or $Pick -gt @($found.Options).Count) {
                throw (New-DlUsageError -Message "--pick must be between 1 and $(@($found.Options).Count) (see dl rom ""$text"" --list).")
            }
            $option = @($found.Options)[$Pick - 1]
        } else {
            $option = @($found.Options | Where-Object { $_.picked }) | Select-Object -First 1
            if (-not $option -and -not $romSource.PickFirstWhenUnmatched) {
                $message = "The bot listed $(@($found.Options).Count) result(s) but none has every word of '$text' in its title. See them with --list and take one with --pick."
                return (New-DlResult -Tool 'rom' -Status notFound -Title $text -Message $message)
            }
            if (-not $option) { $option = @($found.Options)[0] }
        }
        $present = $null
        if (-not $request.To) { $present = Find-RomInstalled -Folder (Join-Path $request.Root (Get-RomOptionFolder -Option $option -Request $request)) -Title $option.title }
        if ($present) {
            return (New-DlResult -Tool 'rom' -Status upToDate -Title $option.title -Message "$($option.title) is already installed: $present" -Data @{ paths = @($present) })
        }
        $job = Start-RomOption -Option $option -Request $request -Context $found.Context
        if ($job) { return (Get-RomStartedResult -Job $job -Request $request) }
        if ($picked) { return (New-DlResult -Tool 'rom' -Status notFound -Title $option.title -Message "No usable download links for $($option.title).") }
    }
    $why = if ($lastError) { " Last error: $lastError" } else { '' }
    return (New-DlResult -Tool 'rom' -Status notFound -Title $text -Message "Nothing found for $text.$why")
}

Register-DlCommand -Name 'rom' -Function 'Invoke-DlRom' -Summary 'ROMs from The Repo, the PS2 and Wii archives and the NSWTL Telegram bots' -Worker 'Invoke-DlRomJob' -Control 'Invoke-DlRomControl'
