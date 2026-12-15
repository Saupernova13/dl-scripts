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
