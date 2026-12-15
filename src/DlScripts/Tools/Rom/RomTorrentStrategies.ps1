# The per-console install strategies behind RomTorrentInstall.ps1: each files one shape of finished torrent and
# returns @{ Installed; ManualNote; SteamSync; Reason } (see that file for the rule table and the contract).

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
