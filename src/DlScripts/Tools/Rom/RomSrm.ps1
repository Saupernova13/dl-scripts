# Steam ROM Manager (SRM) integration. We never write a Steam shortcut directly: SRM tracks what it added, so
# driving it (rather than the shortcuts file) means re-running reconciles instead of duplicating.

function Get-RomSrmDefaultPath {
    # EmuDeck's SRM, else the usual location for the platform.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $tools = Get-RomEmuDeckSetting -Name 'toolsPath'
    if (Test-DlWindows) {
        if ($tools) { return (Join-Path $tools 'srm.exe') }
        return (Join-Path (Join-Path (Join-Path $env:SystemDrive 'Emulation') 'tools') 'srm.exe')
    }
    if ($tools) { return (Join-Path $tools 'Steam-ROM-Manager.AppImage') }
    return (Join-Path (Join-Path (Get-DlHomeDir) 'Applications') 'Steam-ROM-Manager.AppImage')
}

function Find-RomSrm {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Configured)

    if ($Configured -and (Test-Path -LiteralPath $Configured)) { return $Configured }
    $default = Get-RomSrmDefaultPath
    if (Test-Path -LiteralPath $default) { return $default }
    $names = if (Test-DlWindows) { @('srm.exe') } else { @('steam-rom-manager', 'srm') }
    foreach ($name in $names) {
        $command = Get-Command $name -ErrorAction SilentlyContinue
        if ($command) { return $command.Source }
    }
    return $null
}

function Find-RomSrmWrapper {
    # The standalone srm-wrapper CLI, preferred over the built-in logic.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Configured)

    if ($Configured -and (Test-Path -LiteralPath $Configured)) { return $Configured }
    foreach ($name in 'srm-wrapper.cmd', 'srm-wrapper') {
        $command = Get-Command $name -ErrorAction SilentlyContinue
        if ($command) { return $command.Source }
    }
    return $null
}

function Get-RomSrmUserDataDir {
    # Windows SRM is portable (userData beside the exe); the Linux AppImage is read-only and uses ~/.config.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$SrmExe)

    if (-not (Test-DlWindows)) {
        $electron = Join-Path (Join-Path (Get-RomRoamingRoot) 'steam-rom-manager') 'userData'
        if (Test-Path -LiteralPath $electron) { return $electron }
    }
    return (Join-Path (Split-Path -Parent $SrmExe) 'userData')
}

function Get-RomSrmEnvironment {
    # SRM's userSettings.json environmentVariables (romsDirectory, steamDirectory), or $null.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SrmExe)

    $path = Join-Path (Get-RomSrmUserDataDir -SrmExe $SrmExe) 'userSettings.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).environmentVariables
    } catch {
        return $null
    }
}

function Get-RomSrmSteamExe {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$SrmExe)

    $environment = Get-RomSrmEnvironment -SrmExe $SrmExe
    $steamDir = if ($environment -and $environment.PSObject.Properties['steamDirectory']) { [string]$environment.steamDirectory } else { '' }
    $exeName = if (Test-DlWindows) { 'steam.exe' } else { 'steam' }
    if ($steamDir) {
        # -PathType Leaf: on Linux ~/.steam/steam/steam is a directory.
        $candidate = Join-Path $steamDir $exeName
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    if (Test-DlWindows) {
        $fallback = Join-Path (Join-Path ${env:ProgramFiles(x86)} 'Steam') 'steam.exe'
        if (Test-Path -LiteralPath $fallback) { return $fallback }
        return $null
    }
    $command = Get-Command 'steam' -CommandType Application -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    return $null
}

function ConvertTo-RomComparablePath {
    # SRM stores parser folders with '${/}' placeholders and mixed separators; fold to '/'.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Path)

    return ([string]$Path -replace '\\', '/').TrimEnd('/')
}

function Test-RomSrmParserCovers {
    # Does a parser's search reach into Target? romDirectory alone does not say: many parsers sit on the base
    # roms folder and pick their platform in the glob, so an ancestor is necessary but not sufficient.
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$ParserDir, [string]$Glob, [string]$Target)

    if (-not $ParserDir -or -not $Target) { return $false }
    if ($ParserDir -ieq $Target) { return $true }
    $prefix = $ParserDir.TrimEnd('/') + '/'
    if (-not $Target.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    $leaf = ($Target.Substring($prefix.Length) -split '/')[0]
    $lead = ($Glob -split '/')[0]
    # '**' or a '${title}' first segment walks everything below romDirectory.
    if (-not $lead -or $lead -like '**' -or $lead -match '^\*' -or $lead -match '\$\{') { return $true }
    return (@($lead -split '[@!(){}|,]' | Where-Object { $_ }) -contains $leaf)
}

function Get-RomSrmParserId {
    # Parsers to enable so RomDest is picked up, or nothing when an enabled parser already covers it. One console
    # is served by one emulator: two enabled parsers over a folder make every title show twice.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SrmExe, [Parameter(Mandatory)][string]$RomDest, [string]$RomsBase)

    $configPath = Join-Path (Get-RomSrmUserDataDir -SrmExe $SrmExe) 'userConfigurations.json'
    if (-not (Test-Path -LiteralPath $configPath)) { return @() }
    try {
        $parsers = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    } catch {
        Write-DlLog -Level WARN -Message 'Could not parse SRM userConfigurations.json; skipping parser enable.'
        return @()
    }
    $environment = Get-RomSrmEnvironment -SrmExe $SrmExe
    $romsDir = if ($environment -and $environment.PSObject.Properties['romsDirectory'] -and $environment.romsDirectory) { [string]$environment.romsDirectory } else { $RomsBase }
    $target = ConvertTo-RomComparablePath -Path $RomDest
    $exact = @()
    foreach ($parser in @($parsers)) {
        if (-not $parser.romDirectory) { continue }
        $dir = ConvertTo-RomComparablePath -Path (([string]$parser.romDirectory -replace [regex]::Escape('${romsdirglobal}'), $romsDir) -replace [regex]::Escape('${/}'), '/')
        $glob = if ($parser.PSObject.Properties['parserInputs'] -and $parser.parserInputs.PSObject.Properties['glob']) { [string]$parser.parserInputs.glob } else { '' }
        $disabled = $parser.PSObject.Properties['disabled'] -and $parser.disabled -eq $true
        if (-not $disabled -and (Test-RomSrmParserCovers -ParserDir $dir -Glob $glob -Target $target)) {
            Write-DlLog -Level DEBUG -Message "Folder $RomDest is already served by '$($parser.configTitle)'."
            return @()
        }
        if ($dir -ieq $target -and $disabled) { $exact += $parser.parserId }
    }
    return @($exact | Select-Object -First 1)
}

function Invoke-RomSrm {
    # Runs SRM and waits; returns its exit code.
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][string]$SrmExe, [string[]]$SrmArgs)

    [void](Import-RomDesktopSessionEnv)
    $options = @{ FilePath = $SrmExe; ArgumentList = $SrmArgs; WorkingDirectory = (Split-Path -Parent $SrmExe); Wait = $true; PassThru = $true }
    if (Test-DlWindows) { $options.WindowStyle = 'Hidden' }
    return (Start-Process @options).ExitCode
}

function Start-RomSteam {
    # Relaunches Steam WITHOUT an administrator token: Start-Process copies the caller's token, and every emulator
    # Steam launches would inherit admin. explorer.exe runs at medium integrity, so it becomes the parent.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SteamExe)

    if (-not (Test-DlWindows)) { Start-Process -FilePath $SteamExe | Out-Null; return }
    $elevated = $false
    try {
        $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        $elevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        Write-DlLog -Level DEBUG -Message "Could not determine elevation: $($_.Exception.Message)"
    }
    if (-not $elevated) { Start-Process -FilePath $SteamExe | Out-Null; return }
    try {
        Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList "`"$SteamExe`"" | Out-Null
    } catch {
        Write-DlLog -Level WARN -Message "explorer.exe handoff failed ($($_.Exception.Message)); starting Steam directly - it will be elevated."
        Start-Process -FilePath $SteamExe | Out-Null
    }
}

function Invoke-RomSrmAdd {
    # The built-in driver, used when srm-wrapper is absent: enable the parser, close Steam, 'srm add', relaunch.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RomDest, [string]$RomsBase)

    $config = Get-DlConfig -Section 'rom'
    $srm = Find-RomSrm -Configured ([string]$config.srmExe)
    if (-not $srm) {
        Write-DlLog -Level WARN -Message "Steam sync skipped: neither srm-wrapper nor Steam ROM Manager was found (EmuDeck installs it at $(Get-RomSrmDefaultPath)). The ROM is in place at: $RomDest"
        return
    }
    if ([bool]$config.srmEnableParser) {
        $ids = @(Get-RomSrmParserId -SrmExe $srm -RomDest $RomDest -RomsBase $RomsBase)
        if ($ids.Count -gt 0) {
            Write-DlLog -Level INFO -Message "Enabling SRM parser(s) for ${RomDest}: $($ids -join ', ')"
            $code = Invoke-RomSrm -SrmExe $srm -SrmArgs (@('enable') + $ids)
            if ($code -ne 0) { Write-DlLog -Level WARN -Message "srm enable exited with code $code." }
        }
    }
    $policy = ([string]$config.srmRestartSteam).ToLowerInvariant()
    $running = [bool](Get-Process -Name steam -ErrorAction SilentlyContinue)
    $restart = switch ($policy) { 'always' { $true } 'never' { $false } default { $running } }
    $steamExe = Get-RomSrmSteamExe -SrmExe $srm
    if ($restart -and $running) {
        if ($steamExe) {
            Write-DlLog -Level INFO -Message 'Shutting down Steam so SRM can apply changes'
            $options = @{ FilePath = $steamExe; ArgumentList = '-shutdown' }
            if (Test-DlWindows) { $options.WindowStyle = 'Hidden' }
            Start-Process @options | Out-Null
            $deadline = (Get-DlUtcNow).AddSeconds(20)
            while ((Get-Process -Name steam -ErrorAction SilentlyContinue) -and (Get-DlUtcNow) -lt $deadline) { Wait-DlDelay -Seconds 0.5 }
            if (Get-Process -Name steam -ErrorAction SilentlyContinue) { Write-DlLog -Level WARN -Message 'Steam did not exit within 20s; the new shortcut may need a manual Steam restart.' }
        } else {
            Write-DlLog -Level WARN -Message 'Steam is running but its path is unknown; it cannot be restarted automatically.'
        }
    }
    $addCode = Invoke-RomSrm -SrmExe $srm -SrmArgs @('add')
    if ($addCode -eq 0) { Write-DlLog -Level SUCCESS -Message 'Steam ROM Manager finished adding games to Steam.' }
    else { Write-DlLog -Level WARN -Message "srm add exited with code $addCode." }
    if ($restart -and ($running -or $policy -eq 'always')) {
        if ($steamExe) { Start-RomSteam -SteamExe $steamExe }
        else { Write-DlLog -Level WARN -Message 'Could not relaunch Steam (path unknown); start it manually to see the new game.' }
    }
}
