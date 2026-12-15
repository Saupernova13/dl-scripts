# Filing a finished torrent's content into a console's ROM folder.
#
# Torrents arrive in every shape (a Switch folder, a lone .iso, an extracted PS3 game dir), so what to do
# with one is data: $script:TORRENT_INSTALL_RULES maps the console folder to a rule, the rule names a
# strategy, and the strategy table maps that name to its function.
#
#   Strategy    folder | files | gamedir | container | rpxdir | manual | generic
#   Exts        extensions the strategy files (files, folder)
#   ExtNotes    ext -> note, shown when every filed file has one of those extensions
#   Then        strategy to try when `files` finds none of Exts
#   Sub         subfolder under the console folder (container)
#   Marker      directory name that marks a game dir (gamedir); Suffix is added to its name
#   ManualExts  gamedir: files that mean "install by hand" when no Marker dir exists
#   Note        manual: what the user still has to do
#   SteamSync   whether Steam ROM Manager has a parser for the result
#
# Strategies are pure filesystem and take -ContentPath -RomDest -Title -Rule -Mode (move|copy) -WorkDir
# [-OnStep]; each returns @{ Installed; ManualNote; SteamSync; Reason }. Nothing installed means Reason says
# why and the downloaded data is untouched. 'move' renames; 'copy' is for a torrent the user already had,
# whose files must stay. Except generic (which replaces a same-named ROM), nothing overwrites: a taken
# destination gets " (2)", " (3)", ...

$script:TORRENT_INSTALL_DEFAULT = @{ Strategy = 'generic'; SteamSync = $true }
$script:TORRENT_INSTALL_RULES = @{
    'switch' = @{ Strategy = 'folder'; Exts = @('.nsp', '.xci', '.nsz', '.xcz'); SteamSync = $true }
    'n3ds' = @{ Strategy = 'files'; Exts = @('.3ds', '.cci', '.cxi', '.3dsx', '.app', '.cia'); SteamSync = $true
        ExtNotes = @{ '.cia' = 'install the .cia in Azahar (File > Install CIA); Steam ROM Manager does not list .cia' } }
    'ps3' = @{ Strategy = 'gamedir'; Marker = 'PS3_GAME'; Suffix = '.ps3'; SteamSync = $true; ManualExts = @('.iso', '.pkg')
        ManualNote = 'RPCS3 must install the .pkg (File > Install Packages); the Steam parser only sees extracted games' }
    'xbox360' = @{ Strategy = 'files'; Exts = @('.iso', '.xex'); Then = 'container'; Sub = 'xbla'; SteamSync = $true }
    'xbox' = @{ Strategy = 'files'; Exts = @('.iso'); SteamSync = $true }
    'wiiu' = @{ Strategy = 'files'; Exts = @('.wua', '.wux', '.wud', '.iso'); Then = 'rpxdir'; SteamSync = $true }
    'psvita' = @{ Strategy = 'manual'; SteamSync = $false; Note = 'NoNpDrm dump: install it in Vita3K, or copy app\<TITLEID> to ux0:app on a Vita' }
    'ps4' = @{ Strategy = 'manual'; SteamSync = $false; Note = 'install the .pkg in shadPS4 and add a shortcut under ps4\shortcuts' }
    'ps5' = @{ Strategy = 'manual'; SteamSync = $false; Note = 'no emulator; kept for reference' }
}
$script:TORRENT_INSTALL_STRATEGIES = @{
    folder = 'Install-TorrentFolder'; files = 'Install-TorrentFiles'; gamedir = 'Install-TorrentGameDir'
    container = 'Install-TorrentContainer'; rpxdir = 'Install-TorrentRpxDir'; manual = 'Install-TorrentManual'
    generic = 'Install-TorrentGeneric'
}

function New-TorrentInstallResult {
    [CmdletBinding()]
    param([string[]]$Installed = @(), $ManualNote = $null, [bool]$SteamSync = $true, [string]$Reason = $null)

    return @{ Installed = @($Installed); ManualNote = $ManualNote; SteamSync = $SteamSync; Reason = $Reason }
}

function New-TorrentFailure {
    [CmdletBinding()]
    param([string]$Reason)

    return (New-TorrentInstallResult -SteamSync $false -Reason $Reason)
}

function Get-TorrentInstallRule {
    [CmdletBinding()]
    param([string]$Folder)

    $key = ([string]$Folder).ToLowerInvariant()
    if ($script:TORRENT_INSTALL_RULES.ContainsKey($key)) { return $script:TORRENT_INSTALL_RULES[$key] }
    return $script:TORRENT_INSTALL_DEFAULT
}

function Get-TorrentTitleName {
    # The folder or file name a title files under; the content's own name when the title leaves nothing.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Title, [string]$ContentPath)

    $name = Get-SafeRomName -Name $Title
    if (-not $name) { $name = Get-SafeRomName -Name ([System.IO.Path]::GetFileNameWithoutExtension($ContentPath)) }
    if (-not $name) { $name = 'torrent' }
    return $name
}

function Move-TorrentItem {
    # Places a file or folder at a free path under Dir ("<Name> (n)<Suffix>" when taken) and returns where it landed.
    [CmdletBinding()]
    param([string]$Source, [string]$Dir, [string]$Name, [string]$Suffix = '', [string]$Mode = 'move')

    Initialize-DlDirectory -Path $Dir | Out-Null
    $dest = Join-Path $Dir "$Name$Suffix"
    for ($n = 2; Test-Path -LiteralPath $dest; $n++) {
        $dest = Join-Path $Dir "$Name ($n)$Suffix"
    }
    if ($Mode -eq 'copy') { Copy-Item -LiteralPath $Source -Destination $dest -Recurse -ErrorAction Stop }
    else { Move-Item -LiteralPath $Source -Destination $dest -ErrorAction Stop }
    if (-not (Test-Path -LiteralPath $dest)) { throw "Did not appear at destination: $dest" }
    Write-DlLog -Level SUCCESS -Message "Filed: $dest"
    return $dest
}

function Move-TorrentFile {
    [CmdletBinding()]
    param([string]$Source, [string]$Dir, [string]$Mode = 'move')

    $leaf = Get-SafeRomName -Name ([System.IO.Path]::GetFileName($Source))
    return (Move-TorrentItem -Source $Source -Dir $Dir -Name ([System.IO.Path]::GetFileNameWithoutExtension($leaf)) `
            -Suffix ([System.IO.Path]::GetExtension($leaf)) -Mode $Mode)
}

function Get-TorrentFiles {
    # Files under Path (or Path itself when it is a file) with an extension in Exts; all when Exts is empty.
    [CmdletBinding()]
    param([string]$Path, [string[]]$Exts = @())

    $items = if (Test-Path -LiteralPath $Path -PathType Leaf) { @(Get-Item -LiteralPath $Path -Force) }
    else { @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue) }
    return @($items | Where-Object { -not $Exts -or $Exts -contains $_.Extension.ToLowerInvariant() } | Sort-Object FullName)
}

function Test-TorrentIsDir {
    [CmdletBinding()]
    param([string]$Path)

    return (Test-Path -LiteralPath $Path -PathType Container)
}

function Send-TorrentStep {
    [CmdletBinding()]
    param([scriptblock]$OnStep, [string]$Step)

    if ($OnStep) { & $OnStep $Step }
}

function Expand-TorrentArchives {
    # Unpacks every archive under Path into WorkDir; returns @{ Archive; Dir } per archive.
    [CmdletBinding()]
    param([string]$Path, [string]$WorkDir, [scriptblock]$OnStep)

    $out = @()
    foreach ($file in @(Get-TorrentFiles -Path $Path | Where-Object { Get-RomArchiveType -Path $_.FullName })) {
        Send-TorrentStep -OnStep $OnStep -Step 'extracting'
        $dir = Join-Path (Join-Path $WorkDir 'extracted') ('{0}_{1}' -f [System.IO.Path]::GetFileNameWithoutExtension($file.Name), [guid]::NewGuid().ToString('N').Substring(0, 8))
        Expand-RomArchive -ArchivePath $file.FullName -OutDir $dir
        $out += @{ Archive = $file.FullName; Dir = $dir }
    }
    return @($out)
}

function Get-TorrentWorkCopy {
    # A copy of Path inside WorkDir when copying (so the filing code may consume it), else Path itself.
    [CmdletBinding()]
    param([string]$Path, [string]$Mode, [string]$WorkDir, [string]$Tag = '0')

    if ($Mode -ne 'copy') { return $Path }
    $dir = Initialize-DlDirectory -Path (Join-Path (Join-Path $WorkDir 'copy') $Tag)
    $dest = Join-Path $dir ([System.IO.Path]::GetFileName($Path))
    Copy-Item -LiteralPath $Path -Destination $dest -ErrorAction Stop
    return $dest
}

function Find-TorrentMarkerDir {
    # The shallowest directory under Path (Path included) that has a child directory named Marker.
    [CmdletBinding()]
    param([string]$Path, [string]$Marker)

    if (-not (Test-TorrentIsDir -Path $Path)) { return $null }
    if (Test-Path -LiteralPath (Join-Path $Path $Marker) -PathType Container) { return $Path }
    $hit = @(Get-ChildItem -LiteralPath $Path -Recurse -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ieq $Marker } |
            Sort-Object { ($_.FullName -split '[\\/]').Count }, FullName) | Select-Object -First 1
    if ($hit) { return $hit.Parent.FullName }
    return $null
}

function Install-TorrentFolder {
    # switch: a folder keeps base game, updates and DLC together; a lone .nsp/.xci is filed flat.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $exts = @($Rule.Exts)
    if (@(Get-TorrentFiles -Path $ContentPath -Exts $exts).Count -eq 0) {
        return (New-TorrentFailure -Reason "No $($exts -join '/') files found in the torrent.")
    }
    Send-TorrentStep -OnStep $OnStep -Step 'filing'
    $placed = if (Test-TorrentIsDir -Path $ContentPath) {
        Move-TorrentItem -Source $ContentPath -Dir $RomDest -Name (Get-TorrentTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    } else {
        Move-TorrentFile -Source $ContentPath -Dir $RomDest -Mode $Mode
    }
    return (New-TorrentInstallResult -Installed @($placed) -SteamSync ([bool]$Rule.SteamSync))
}

function Get-TorrentExtNote {
    [CmdletBinding()]
    param($Rule, [string[]]$Paths)

    if (-not $Rule.ContainsKey('ExtNotes') -or $Paths.Count -eq 0) { return $null }
    $exts = @($Paths | ForEach-Object { [System.IO.Path]::GetExtension($_).ToLowerInvariant() } | Select-Object -Unique)
    foreach ($extension in $exts) {
        if (-not $Rule.ExtNotes.ContainsKey($extension)) { return $null }
    }
    return [string]$Rule.ExtNotes[$exts[0]]
}

function Install-TorrentFiles {
    # n3ds, xbox360, xbox, wiiu: matching files filed flat; archives unpacked when none match; Rule.Then next.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $exts = @($Rule.Exts)
    $found = @(Get-TorrentFiles -Path $ContentPath -Exts $exts)
    $unpacked = @()
    if ($found.Count -eq 0) {
        $unpacked = @(Expand-TorrentArchives -Path $ContentPath -WorkDir $WorkDir -OnStep $OnStep)
        foreach ($entry in $unpacked) { $found += @(Get-TorrentFiles -Path $entry.Dir -Exts $exts) }
    }
    if ($found.Count -eq 0) {
        foreach ($entry in $unpacked) { Remove-Item -LiteralPath $entry.Dir -Recurse -Force -ErrorAction SilentlyContinue }
        if ($Rule.ContainsKey('Then')) {
            $next = $script:TORRENT_INSTALL_STRATEGIES[[string]$Rule.Then]
            return (& $next -ContentPath $ContentPath -RomDest $RomDest -Title $Title -Rule $Rule -Mode $Mode -WorkDir $WorkDir -OnStep $OnStep)
        }
        return (New-TorrentFailure -Reason "No $($exts -join '/') files found in the torrent.")
    }
    Send-TorrentStep -OnStep $OnStep -Step 'filing'
    $placed = @()
    foreach ($file in $found) {
        $fromWork = $file.FullName.StartsWith((Join-Path $WorkDir 'extracted'), [System.StringComparison]::OrdinalIgnoreCase)
        $placed += Move-TorrentFile -Source $file.FullName -Dir $RomDest -Mode $(if ($fromWork) { 'move' } else { $Mode })
    }
    foreach ($entry in $unpacked) {
        Remove-Item -LiteralPath $entry.Dir -Recurse -Force -ErrorAction SilentlyContinue
        if ($Mode -ne 'copy') { Remove-Item -LiteralPath $entry.Archive -Force -ErrorAction SilentlyContinue }
    }
    Remove-RomEmptyDirectory -Path (Join-Path $WorkDir 'extracted')
    return (New-TorrentInstallResult -Installed $placed -SteamSync ([bool]$Rule.SteamSync) -ManualNote (Get-TorrentExtNote -Rule $Rule -Paths $placed))
}

function Install-TorrentContainer {
    # xbox360 fallback: a GOD/XBLA container folder goes under <console>\<Rule.Sub>\<Title>.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    if (-not (Test-TorrentIsDir -Path $ContentPath) -or @(Get-TorrentFiles -Path $ContentPath).Count -eq 0) {
        return (New-TorrentFailure -Reason 'Nothing installable: no matching file and no content folder in the torrent.')
    }
    Send-TorrentStep -OnStep $OnStep -Step 'filing'
    $placed = Move-TorrentItem -Source $ContentPath -Dir (Join-Path $RomDest ([string]$Rule.Sub)) `
        -Name (Get-TorrentTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    return (New-TorrentInstallResult -Installed @($placed) -SteamSync ([bool]$Rule.SteamSync))
}

function Install-TorrentRpxDir {
    # wiiu fallback: the game directory is the parent of a `code` folder holding an .rpx.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $rpx = @(Get-TorrentFiles -Path $ContentPath -Exts @('.rpx') | Where-Object { $_.Directory.Name -ieq 'code' } |
            Sort-Object { ($_.FullName -split '[\\/]').Count }, FullName) | Select-Object -First 1
    if (-not $rpx) { return (New-TorrentFailure -Reason 'Nothing installable: no game file and no code\*.rpx folder in the torrent.') }
    Send-TorrentStep -OnStep $OnStep -Step 'filing'
    $placed = Move-TorrentItem -Source $rpx.Directory.Parent.FullName -Dir $RomDest `
        -Name (Get-TorrentTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    return (New-TorrentInstallResult -Installed @($placed) -SteamSync ([bool]$Rule.SteamSync))
}

function Install-TorrentManual {
    # Keeps the content as it is under <console>\<Title>\ (a lone file goes flat); the user finishes by hand.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    if (@(Get-TorrentFiles -Path $ContentPath).Count -eq 0) { return (New-TorrentFailure -Reason 'The torrent holds no files.') }
    Send-TorrentStep -OnStep $OnStep -Step 'filing'
    $placed = if (Test-TorrentIsDir -Path $ContentPath) {
        Move-TorrentItem -Source $ContentPath -Dir $RomDest -Name (Get-TorrentTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    } else {
        Move-TorrentFile -Source $ContentPath -Dir $RomDest -Mode $Mode
    }
    return (New-TorrentInstallResult -Installed @($placed) -ManualNote $Rule.Note -SteamSync $false)
}

function Install-TorrentGameDir {
    # ps3: the directory holding PS3_GAME becomes <console>\<Title>.ps3; without one a .pkg/.iso is kept for hand install.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $game = Find-TorrentMarkerDir -Path $ContentPath -Marker ([string]$Rule.Marker)
    if ($game) {
        Send-TorrentStep -OnStep $OnStep -Step 'filing'
        $placed = Move-TorrentItem -Source $game -Dir $RomDest -Name (Get-TorrentTitleName -Title $Title -ContentPath $ContentPath) `
            -Suffix ([string]$Rule.Suffix) -Mode $Mode
        return (New-TorrentInstallResult -Installed @($placed) -SteamSync ([bool]$Rule.SteamSync))
    }
    if (@(Get-TorrentFiles -Path $ContentPath -Exts @($Rule.ManualExts)).Count -gt 0) {
        return (Install-TorrentManual -ContentPath $ContentPath -RomDest $RomDest -Title $Title -Rule @{ Note = $Rule.ManualNote } `
                -Mode $Mode -WorkDir $WorkDir -OnStep $OnStep)
    }
    return (New-TorrentFailure -Reason "No $($Rule.Marker) folder (and no $(@($Rule.ManualExts) -join '/') file) found in the torrent.")
}

function Install-TorrentGeneric {
    # Everything else: a file or lone archive goes through the web filing; otherwise a .cue with its .bin files,
    # or the largest ROM file.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $steam = [bool]$Rule.SteamSync
    $single = $null
    if (-not (Test-TorrentIsDir -Path $ContentPath)) {
        $single = $ContentPath
    } else {
        $archives = @(Get-TorrentFiles -Path $ContentPath | Where-Object { Get-RomArchiveType -Path $_.FullName })
        if ($archives.Count -eq 1) { $single = $archives[0].FullName }
    }
    if ($single) {
        $source = Get-TorrentWorkCopy -Path $single -Mode $Mode -WorkDir $WorkDir
        $placed = @(Install-RomFromDownload -DownloadedPath $source -RomDest $RomDest -WorkDir $WorkDir -OnStep $OnStep)[-1]
        if (-not $placed) { return (New-TorrentFailure -Reason 'No ROM file found in the download.') }
        return (New-TorrentInstallResult -Installed @($placed) -SteamSync $steam)
    }
    $roms = @(Get-TorrentFiles -Path $ContentPath -Exts $script:ROM_EXTS)
    if ($roms.Count -eq 0) { return (New-TorrentFailure -Reason 'No ROM file found in the torrent.') }
    $cues = @($roms | Where-Object { $_.Extension -ieq '.cue' })
    $pick = if ($cues.Count -gt 0) {
        $dirs = @($cues | ForEach-Object { $_.DirectoryName } | Select-Object -Unique)
        @($cues) + @($roms | Where-Object { $_.Extension -ieq '.bin' -and $dirs -contains $_.DirectoryName })
    } else {
        @($roms | Sort-Object Length -Descending | Select-Object -First 1)
    }
    Send-TorrentStep -OnStep $OnStep -Step 'filing'
    # Copying: stage every file first, so a .cue and its .bin files sit together when filed.
    $dirIndex = @{}
    $sources = @()
    foreach ($file in $pick) {
        if ($Mode -ne 'copy') { $sources += $file.FullName; continue }
        if (-not $dirIndex.ContainsKey($file.DirectoryName)) { $dirIndex[$file.DirectoryName] = [string]$dirIndex.Count }
        $sources += Get-TorrentWorkCopy -Path $file.FullName -Mode $Mode -WorkDir $WorkDir -Tag $dirIndex[$file.DirectoryName]
    }
    $placed = @()
    foreach ($source in $sources) {
        # A .bin already moved along with its .cue is gone from here.
        if (Test-Path -LiteralPath $source) { $placed += @(Move-RomToDest -SourcePath $source -DestDir $RomDest)[-1] }
    }
    return (New-TorrentInstallResult -Installed $placed -SteamSync $steam)
}

function Invoke-TorrentInstall {
    # Installs ContentPath per the rule for Folder. Never throws: a failure is a result with a Reason.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ContentPath,
        [Parameter(Mandatory)][string]$RomDest,
        [string]$Title = '',
        [string]$Folder = '',
        [string]$Mode = 'move',
        [Parameter(Mandatory)][string]$WorkDir,
        [scriptblock]$OnStep
    )

    if (-not (Test-Path -LiteralPath $ContentPath)) { return (New-TorrentFailure -Reason "Downloaded content not found: $ContentPath") }
    $rule = Get-TorrentInstallRule -Folder $Folder
    $function = $script:TORRENT_INSTALL_STRATEGIES[[string]$rule.Strategy]
    try {
        $result = @(& $function -ContentPath $ContentPath -RomDest $RomDest -Title $Title -Rule $rule -Mode $Mode -WorkDir $WorkDir -OnStep $OnStep)
        return $result[-1]
    } catch {
        return (New-TorrentFailure -Reason "Install failed: $($_.Exception.Message)")
    }
}
