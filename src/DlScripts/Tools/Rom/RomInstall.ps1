# Filing a finished download into a console's ROM folder: a web download, a torrent's content or one file of
# one. Invoke-RomInstall is the one entry point.
#
# Downloads arrive in every shape (a Switch folder, a lone .iso, a zip, split rar parts), so what to do with
# one is data: $script:ROM_INSTALL_RULES maps the console folder to a rule, the rule names a strategy, and the
# strategy table maps that name to its function.
#
#   Strategy    folder | files | gamedir | container | rpxdir | xexdir | manual | generic
#   Exts        extensions the strategy files (files, folder)
#   ExtNotes    ext -> note, shown when every filed file has one of those extensions
#   Then        strategy to try when `files` finds none of Exts
#   Sub         subfolder under the console folder (container)
#   Marker      directory name that marks a game dir (gamedir); Suffix is added to its name
#   ManualExts  gamedir: files that mean "install by hand" when no Marker dir exists
#   Note        manual: what the user still has to do
#   FolderNote  xexdir: what the user still has to do with a folder that holds a .xex
#   SteamSync   whether Steam ROM Manager has a parser for the result
#   KeepZipped  the emulator opens the archive itself: nothing is unpacked
#
# Strategies are pure filesystem and take -ContentPath -RomDest -Title -Rule -Mode (move|copy) -WorkDir
# [-OnStep]; each returns @{ Installed; ManualNote; SteamSync; Reason }. They never unpack: with nothing to file
# (or a folder still packed) they fail, and Invoke-RomInstall unpacks every archive in the content into
# <WorkDir>\extracted and runs the strategy again on that, always moving. Nothing installed means Reason says
# why and the downloaded data is untouched; the archives are deleted only when the install worked and no file
# of 1 MB or more was left unfiled. 'move' renames; 'copy' is for a torrent the user already had, whose files
# must stay. A game's files replace same-named files already in the console folder (generic); a folder or a
# file filed under a name that is taken gets " (2)", " (3)", ...

$script:ROM_INSTALL_DEFAULT = @{ Strategy = 'generic'; SteamSync = $true }
# Kept exactly as downloaded: these emulators open the archive themselves.
$script:ROM_INSTALL_AS_IS = @{ Strategy = 'folder'; Exts = @(); KeepZipped = $true; SteamSync = $true }
$script:ROM_INSTALL_RULES = @{
    'arcade' = $script:ROM_INSTALL_AS_IS
    'dos' = $script:ROM_INSTALL_AS_IS
    'windows' = $script:ROM_INSTALL_AS_IS
    'scummvm' = $script:ROM_INSTALL_AS_IS
    'switch' = @{ Strategy = 'folder'; Exts = @('.nsp', '.xci', '.nsz', '.xcz'); SteamSync = $true }
    'n3ds' = @{ Strategy = 'files'; Exts = @('.3ds', '.cci', '.cxi', '.3dsx', '.app', '.cia'); SteamSync = $true
        ExtNotes = @{ '.cia' = 'install the .cia in Azahar (File > Install CIA); Steam ROM Manager does not list .cia' } }
    'ps3' = @{ Strategy = 'gamedir'; Marker = 'PS3_GAME'; Suffix = '.ps3'; SteamSync = $true; ManualExts = @('.iso', '.pkg')
        ManualNote = 'RPCS3 must install the .pkg (File > Install Packages); the Steam parser only sees extracted games' }
    'xbox360' = @{ Strategy = 'files'; Exts = @('.iso'); Then = 'xexdir'; Sub = 'xbla'; SteamSync = $true
        FolderNote = 'open default.xex in Xenia: Steam ROM Manager only lists .iso games and xbla folders' }
    'xbox' = @{ Strategy = 'files'; Exts = @('.iso'); SteamSync = $true }
    'wiiu' = @{ Strategy = 'files'; Exts = @('.wua', '.wux', '.wud', '.iso'); Then = 'rpxdir'; SteamSync = $true }
    'psvita' = @{ Strategy = 'manual'; SteamSync = $false; Note = 'NoNpDrm dump: install it in Vita3K, or copy app\<TITLEID> to ux0:app on a Vita' }
    'ps4' = @{ Strategy = 'manual'; SteamSync = $false; Note = 'install the .pkg in shadPS4 and add a shortcut under ps4\shortcuts' }
    'ps5' = @{ Strategy = 'manual'; SteamSync = $false; Note = 'no emulator; kept for reference' }
}
$script:ROM_INSTALL_STRATEGIES = @{
    folder = 'Install-RomFolder'; files = 'Install-RomFiles'; gamedir = 'Install-RomGameDir'
    container = 'Install-RomContainer'; rpxdir = 'Install-RomRpxDir'; xexdir = 'Install-RomXexDir'; manual = 'Install-RomManual'
    generic = 'Install-RomGeneric'
}

function New-RomInstallResult {
    [CmdletBinding()]
    param([string[]]$Installed = @(), $ManualNote = $null, [bool]$SteamSync = $true, [string]$Reason = $null)

    return @{ Installed = @($Installed); ManualNote = $ManualNote; SteamSync = $SteamSync; Reason = $Reason }
}

function New-RomInstallFailure {
    [CmdletBinding()]
    param([string]$Reason)

    return (New-RomInstallResult -SteamSync $false -Reason $Reason)
}

function Get-RomInstallRule {
    [CmdletBinding()]
    param([string]$Folder)

    $key = ([string]$Folder).ToLowerInvariant()
    if ($script:ROM_INSTALL_RULES.ContainsKey($key)) { return $script:ROM_INSTALL_RULES[$key] }
    return $script:ROM_INSTALL_DEFAULT
}

function Get-RomTitleName {
    # The folder or file name a title files under; the content's own name when the title leaves nothing.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Title, [string]$ContentPath)

    $name = Get-SafeRomName -Name $Title
    if (-not $name) { $name = Get-SafeRomName -Name ([System.IO.Path]::GetFileNameWithoutExtension($ContentPath)) }
    if (-not $name) { $name = 'torrent' }
    return $name
}

function Move-RomItem {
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

function Move-RomFile {
    [CmdletBinding()]
    param([string]$Source, [string]$Dir, [string]$Mode = 'move')

    $leaf = Get-SafeRomName -Name ([System.IO.Path]::GetFileName($Source))
    return (Move-RomItem -Source $Source -Dir $Dir -Name ([System.IO.Path]::GetFileNameWithoutExtension($leaf)) `
            -Suffix ([System.IO.Path]::GetExtension($leaf)) -Mode $Mode)
}

function Get-RomContentFile {
    # Files under Path (or Path itself when it is a file) with an extension in Exts; all when Exts is empty.
    [CmdletBinding()]
    param([string]$Path, [string[]]$Exts = @())

    $items = if (Test-Path -LiteralPath $Path -PathType Leaf) { @(Get-Item -LiteralPath $Path -Force) }
    else { @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue) }
    return @($items | Where-Object { -not $_.Name.StartsWith('._') -and (-not $Exts -or $Exts -contains $_.Extension.ToLowerInvariant()) } | Sort-Object FullName)
}

function Test-RomIsDir {
    [CmdletBinding()]
    param([string]$Path)

    return (Test-Path -LiteralPath $Path -PathType Container)
}

function Send-RomStep {
    [CmdletBinding()]
    param([scriptblock]$OnStep, [string]$Step)

    if ($OnStep) { & $OnStep $Step }
}

function Expand-RomContent {
    # Unpacks archive sets into Folder: one straight into it, several each into a folder named after the archive.
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Archive, [Parameter(Mandatory)][string]$Folder)

    foreach ($set in $Archive) {
        $target = $Folder
        if ($Archive.Count -gt 1) {
            $name = [System.IO.Path]::GetFileNameWithoutExtension((Get-DlArchiveVolume -Name ([System.IO.Path]::GetFileName($set.First))).Key)
            $target = Join-Path $Folder $name
            for ($n = 2; Test-Path -LiteralPath $target; $n++) { $target = Join-Path $Folder "$name ($n)" }
        }
        Expand-DlArchive -Path $set.First -Destination $target
    }
}

function Find-RomMarkerDir {
    # The shallowest directory under Path (Path included) that has a child directory named Marker.
    [CmdletBinding()]
    param([string]$Path, [string]$Marker)

    if (-not (Test-RomIsDir -Path $Path)) { return $null }
    if (Test-Path -LiteralPath (Join-Path $Path $Marker) -PathType Container) { return $Path }
    $hit = @(Get-ChildItem -LiteralPath $Path -Recurse -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ieq $Marker } |
            Sort-Object { ($_.FullName -split '[\\/]').Count }, FullName) | Select-Object -First 1
    if ($hit) { return $hit.Parent.FullName }
    return $null
}

function Invoke-RomStrategy {
    # Runs the rule's strategy; a throw is a failure result, so the entry point never throws.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $function = $script:ROM_INSTALL_STRATEGIES[[string]$Rule.Strategy]
    try {
        $result = @(& $function -ContentPath $ContentPath -RomDest $RomDest -Title $Title -Rule $Rule -Mode $Mode -WorkDir $WorkDir -OnStep $OnStep)
        return $result[-1]
    } catch {
        return (New-RomInstallFailure -Reason "Install failed: $($_.Exception.Message)")
    }
}

function Remove-RomArchive {
    # Deletes the unpacked archives once their content is filed, unless a big file was left unfiled: then the archive stays.
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Archive, [Parameter(Mandatory)][string]$Extracted)

    $left = @(Get-RomLeftover -Path $Extracted)
    if ($left.Count -gt 0) {
        Write-DlLog -Level WARN -Message "Kept the archive: not filed from it: $(($left | ForEach-Object { $_.Name }) -join ', ')"
        return
    }
    foreach ($set in $Archive) { Remove-Item -LiteralPath $set.Files -Force -ErrorAction SilentlyContinue }
}

function Invoke-RomInstall {
    # Installs ContentPath per the rule for Folder, unpacking archives when the content as it is has nothing to file.
    # Never throws: a failure is a result with a Reason.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ContentPath,
        [Parameter(Mandatory)][string]$RomDest,
        [string]$Title = '',
        [string]$Folder = '',
        [string]$Mode = 'move',
        [Parameter(Mandatory)][string]$WorkDir,
        [switch]$NoExtract,
        [scriptblock]$OnStep
    )

    if (-not (Test-Path -LiteralPath $ContentPath)) { return (New-RomInstallFailure -Reason "Downloaded content not found: $ContentPath") }
    $rule = Get-RomInstallRule -Folder $Folder
    if ($NoExtract) { $rule = @{} + $script:ROM_INSTALL_AS_IS; $rule.SteamSync = [bool](Get-RomInstallRule -Folder $Folder).SteamSync }
    $archives = @()
    if (-not $rule.ContainsKey('KeepZipped')) {
        $archives = @(Get-DlArchiveSet -Path $ContentPath | Where-Object { $script:ROM_ZIP_FORMATS -notcontains [System.IO.Path]::GetExtension($_.First).ToLowerInvariant() })
    }
    $title = Get-RomTitleName -Title $Title -ContentPath $ContentPath
    $extracted = Join-Path $WorkDir 'extracted'
    try {
        $result = $null
        $isArchive = $archives.Count -gt 0 -and (Test-Path -LiteralPath $ContentPath -PathType Leaf)
        if (-not $isArchive) {
            $result = Invoke-RomStrategy -ContentPath $ContentPath -RomDest $RomDest -Title $title -Rule $rule -Mode $Mode -WorkDir $WorkDir -OnStep $OnStep
        }
        if ($archives.Count -gt 0 -and (-not $result -or $result.Reason)) {
            Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_EXTRACTING
            Remove-Item -LiteralPath $extracted -Recurse -Force -ErrorAction SilentlyContinue
            try {
                Expand-RomContent -Archive $archives -Folder $extracted
            } catch {
                return (New-RomInstallFailure -Reason "Could not unpack the download: $($_.Exception.Message)")
            }
            $result = Invoke-RomStrategy -ContentPath $extracted -RomDest $RomDest -Title $title -Rule $rule -Mode 'move' -WorkDir $WorkDir -OnStep $OnStep
            if (-not $result.Reason -and $Mode -eq 'move') { Remove-RomArchive -Archive $archives -Extracted $extracted }
        }
        return $result
    } finally {
        Remove-Item -LiteralPath $extracted -Recurse -Force -ErrorAction SilentlyContinue
    }
}
