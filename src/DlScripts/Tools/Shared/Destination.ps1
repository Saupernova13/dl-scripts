# Where a download goes (ADR 0008): the one resolver every tool uses, over the drive registry client.

$script:DL_HOME_FOLDERS = @{
    tv           = @('TV')
    movie        = @('Movies')
    anime_series = @('Anime', 'Series')
    anime_movie  = @('Anime', 'Movies')
    book         = @('Books')
    manga        = @('Manga')
    comic        = @('Comics')
    game_pc      = @('Games')
    rom          = @('Emulation', 'roms')
    download     = @('Downloads')
}

Register-DlConfigDefaults -Section 'driveRegistry' -Values @{ url = 'http://127.0.0.1:9600' }
Register-DlConfigDefaults -Section 'destinations' -Values @{
    tv           = $null
    movie        = $null
    anime_series = $null
    anime_movie  = $null
    book         = $null
    manga        = $null
    comic        = $null
    game_pc      = $null
    rom          = $null
    download     = $null
}

function Get-DlHomeFallback {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Media)

    $path = Get-DlHomeDir
    foreach ($part in $script:DL_HOME_FOLDERS[$Media]) {
        $path = Join-Path $path $part
    }
    return $path
}

function Select-DlDestination {
    # Returns @{ Path; Source } where Source names which rule chose the folder.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$Media,
        [string]$Override
    )

    if ($Override) {
        return @{ Path = $Override; Source = '--dest' }
    }
    $configured = (Get-DlConfig -Section 'destinations')[$Media]
    if ($configured) {
        return @{ Path = [string]$configured; Source = "config destinations.$Media" }
    }
    if ($Media -eq 'download') {
        # The registry places media types only; a pasted link has none.
        return @{ Path = (Get-DlHomeFallback -Media $Media); Source = 'Downloads folder' }
    }
    $registered = Get-DriveRegistryPath -BaseUrl (Get-DlConfig -Section 'driveRegistry').url -Media $Media
    if ($registered) {
        return @{ Path = $registered; Source = 'drive registry' }
    }
    $fallback = Get-DlHomeFallback -Media $Media
    Write-DlLog -Level WARN -Message "The drive registry gave no folder for '$Media' (it is not running, or no drive advertises it); using $fallback."
    return @{ Path = $fallback; Source = 'home fallback' }
}

function Assert-DlDriveConnected {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $root = [System.IO.Path]::GetPathRoot($Path)
    if ($root -and -not (Test-Path -LiteralPath $root)) {
        throw "Destination drive '$root' is not connected, so '$Path' cannot be used."
    }
}

function Resolve-DlDestination {
    <#
    .SYNOPSIS
    Chooses and checks the folder a download goes to; creates nothing.
    .DESCRIPTION
    The first of these that gives a folder wins: -Override (--dest), destinations.<media> in
    config, the drive registry, then a folder under home with a warning. The choice is logged at INFO. The folder must be on a
    connected drive (otherwise this throws naming the path). The folder itself is not created, so a
    --list run leaves the disk alone: whatever saves into it creates it. -SubPath is appended to whichever was chosen.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('tv', 'movie', 'anime_series', 'anime_movie', 'book', 'manga', 'comic', 'game_pc', 'rom', 'download')]
        [string]$Media,
        [string]$Override,
        [string]$SubPath
    )

    $choice = Select-DlDestination -Media $Media -Override $Override
    $path = $choice.Path
    if ($SubPath) {
        $path = Join-Path $path $SubPath
    }
    $path = [System.IO.Path]::GetFullPath($path)
    Assert-DlDriveConnected -Path $path
    Write-DlLog -Level INFO -Message "Destination: $path ($($choice.Source))"
    return $path
}
