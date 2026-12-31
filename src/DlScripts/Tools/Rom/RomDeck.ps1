# What the rom tool needs to know about the machine it runs on: EmuDeck's folders and, on a Steam Deck, the
# session mode (Game Mode or Desktop Mode), Decky Loader and the desktop session Steam ROM Manager needs.

$script:ROM_EMUDECK_SETTINGS = @{ Loaded = $false; Path = ''; Values = @{} }

function Get-RomEmuDeckSettingsFile {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (Test-DlWindows) {
        return (Join-Path (Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'EmuDeck') 'settings.ps1')
    }
    return (Join-Path (Join-Path (Get-DlHomeDir) 'emudeck') 'settings.sh')
}

function Get-RomEmuDeckSetting {
    # One value from EmuDeck's settings file, '' when absent. Both platforms write plain assignments
    # (romsPath="..." / $romsPath="..."); Linux interpolates the storage root, so every quote is stripped.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name, [string]$Path = (Get-RomEmuDeckSettingsFile))

    $cache = $script:ROM_EMUDECK_SETTINGS
    if (-not $cache.Loaded -or $cache.Path -ne $Path) {
        $cache.Values = @{}
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            foreach ($line in @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue)) {
                if ($line -match '^\s*\$?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+?)\s*$') {
                    $cache.Values[$Matches[1]] = $Matches[2] -replace '["'']', ''
                }
            }
        }
        $cache.Loaded = $true
        $cache.Path = $Path
    }
    if ($cache.Values.ContainsKey($Name)) { return [string]$cache.Values[$Name] }
    return ''
}

function Test-RomGameMode {
    # True inside the Deck's gamescope session. The systemd unit is the authority; the process name is not
    # (SteamOS runs the compositor as 'gamescope-wl').
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (Test-DlWindows) { return $false }
    try {
        if ("$(& systemctl --user is-active gamescope-session.service 2>$null)".Trim() -eq 'active') { return $true }
    } catch {
        Write-DlLog -Level DEBUG -Message 'systemctl is not available'
    }
    foreach ($name in 'gamescope-wl', 'gamescope') {
        try {
            $null = & pgrep -x $name 2>$null
            if ($LASTEXITCODE -eq 0) { return $true }
        } catch {
            Write-DlLog -Level DEBUG -Message 'pgrep is not available'
        }
    }
    return $false
}

function Set-RomSteamSession {
    # steamos-session-select: 'plasma' is SteamOS's one-shot desktop, 'gamescope' is Game Mode. False when this is not a Deck.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][ValidateSet('gamescope', 'plasma')][string]$Session)

    if (Test-DlWindows) { return $false }
    $command = Get-Command 'steamos-session-select' -CommandType Application -ErrorAction SilentlyContinue
    if (-not $command) { return $false }
    try {
        & $command.Source $Session 2>$null | Out-Null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Test-RomDeckyPresent {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return (-not (Test-DlWindows) -and (Test-Path -LiteralPath '/etc/systemd/system/plugin_loader.service'))
}

function Test-RomDeckyActive {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Test-RomDeckyPresent)) { return $false }
    try { return ("$(& systemctl is-active plugin_loader 2>$null)".Trim() -eq 'active') } catch { return $false }
}

function Restore-RomDecky {
    # A session switch kills Steam and Decky exits with it; systemd records that as a stop, so it does not come
    # back by itself. Put it back when it was up beforehand.
    [CmdletBinding()]
    param([switch]$WasActive, [int]$SettleSec = 8)

    if (-not $WasActive -or -not (Test-RomDeckyPresent)) { return }
    if ($SettleSec -gt 0) { Wait-DlDelay -Seconds $SettleSec }
    if (Test-RomDeckyActive) { return }
    Write-DlLog -Level INFO -Message 'Decky Loader stopped during the session switch - restarting it'
    try { & systemctl restart plugin_loader 2>$null | Out-Null } catch { Write-DlLog -Level DEBUG -Message 'systemctl restart failed' }
    Wait-DlDelay -Seconds 3
    if (-not (Test-RomDeckyActive)) {
        Write-DlLog -Level WARN -Message 'Could not restart Decky Loader: it needs authorisation this session does not have. Run: sudo systemctl start plugin_loader'
    }
}

function Get-RomDesktopSessionEnv {
    # DISPLAY, XAUTHORITY and friends read from a process of the running desktop session; $null when none has a DISPLAY.
    [CmdletBinding()]
    param([string[]]$ProcessName = @('kwin_x11', 'kwin_wayland', 'plasmashell', 'gamescope', 'steam'))

    $wanted = @('DISPLAY', 'XAUTHORITY', 'XDG_RUNTIME_DIR', 'DBUS_SESSION_BUS_ADDRESS', 'WAYLAND_DISPLAY')
    foreach ($name in $ProcessName) {
        foreach ($process in @(Get-Process -Name $name -ErrorAction SilentlyContinue)) {
            try { $raw = [System.IO.File]::ReadAllText("/proc/$($process.Id)/environ") } catch { continue }
            $found = @{}
            foreach ($entry in $raw.Split([char]0)) {
                $split = $entry.IndexOf('=')
                if ($split -lt 1) { continue }
                $key = $entry.Substring(0, $split)
                if ($wanted -contains $key) { $found[$key] = $entry.Substring($split + 1) }
            }
            if ($found.ContainsKey('DISPLAY')) { return $found }
        }
    }
    return $null
}

function Import-RomDesktopSessionEnv {
    # SRM is Electron and dies over SSH with "Missing X server"; DISPLAY alone is not enough, the XAUTHORITY cookie
    # has a random per-session name, so it is discovered from the session's own processes.
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if ((Test-DlWindows) -or ($env:DISPLAY -and $env:XAUTHORITY)) { return $true }
    $session = Get-RomDesktopSessionEnv
    if (-not $session) {
        Write-DlLog -Level WARN -Message 'No desktop session found. Steam ROM Manager is a GUI app and cannot run headless.'
        return $false
    }
    foreach ($key in $session.Keys) { Set-Item -Path "Env:$key" -Value $session[$key] }
    return $true
}

function Wait-RomDesktopSession {
    # Blocks until a desktop session advertises a DISPLAY: requested is not usable.
    [CmdletBinding()]
    [OutputType([bool])]
    param([int]$TimeoutSec = 120)

    if (Test-DlWindows) { return $true }
    $deadline = (Get-DlUtcNow).AddSeconds($TimeoutSec)
    while ((Get-DlUtcNow) -lt $deadline) {
        if (Get-RomDesktopSessionEnv -ProcessName @('kwin_x11', 'kwin_wayland', 'plasmashell')) { return $true }
        Wait-DlDelay -Seconds 2
    }
    return $false
}

function Get-RomSessionMode {
    # 'windows' | 'gamemode' | 'desktop'; written into queue entries, so these strings are a contract.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (Test-DlWindows) { return 'windows' }
    if (Test-RomGameMode) { return 'gamemode' }
    return 'desktop'
}

function Get-RomRoamingRoot {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (Test-DlWindows) { return $env:APPDATA }
    if ($env:XDG_CONFIG_HOME) { return $env:XDG_CONFIG_HOME }
    return (Join-Path (Get-DlHomeDir) '.config')
}
