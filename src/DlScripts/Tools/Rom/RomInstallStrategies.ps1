# The per-console install strategies behind RomInstall.ps1: each files one shape of finished download and
# returns @{ Installed; ManualNote; SteamSync; Reason } (see that file for the rule table and the contract).

function Install-RomFolder {
    # switch: a folder keeps base game, updates and DLC together; a lone .nsp/.xci is filed flat.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $exts = @($Rule.Exts)
    if (@(Get-RomContentFile -Path $ContentPath -Exts $exts).Count -eq 0) {
        return (New-RomInstallFailure -Reason "No $($exts -join '/') files found in the download.")
    }
    Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_FILING
    $placed = if (Test-RomIsDir -Path $ContentPath) {
        Move-RomItem -Source $ContentPath -Dir $RomDest -Name (Get-RomTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    } else {
        Move-RomFile -Source $ContentPath -Dir $RomDest -Mode $Mode
    }
    return (New-RomInstallResult -Installed @($placed) -SteamSync ([bool]$Rule.SteamSync))
}

function Get-RomExtNote {
    [CmdletBinding()]
    param($Rule, [string[]]$Paths)

    if (-not $Rule.ContainsKey('ExtNotes') -or $Paths.Count -eq 0) { return $null }
    $exts = @($Paths | ForEach-Object { [System.IO.Path]::GetExtension($_).ToLowerInvariant() } | Select-Object -Unique)
    foreach ($extension in $exts) {
        if (-not $Rule.ExtNotes.ContainsKey($extension)) { return $null }
    }
    return [string]$Rule.ExtNotes[$exts[0]]
}

function Install-RomFiles {
    # n3ds, xbox360, xbox, wiiu: matching files filed flat; Rule.Then next when there are none.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $exts = @($Rule.Exts)
    $found = @(Get-RomContentFile -Path $ContentPath -Exts $exts)
    if ($found.Count -eq 0) {
        if ($Rule.ContainsKey('Then')) {
            $next = $script:ROM_INSTALL_STRATEGIES[[string]$Rule.Then]
            return (& $next -ContentPath $ContentPath -RomDest $RomDest -Title $Title -Rule $Rule -Mode $Mode -WorkDir $WorkDir -OnStep $OnStep)
        }
        return (New-RomInstallFailure -Reason "No $($exts -join '/') files found in the download.")
    }
    Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_FILING
    $placed = @($found | ForEach-Object { Move-RomFile -Source $_.FullName -Dir $RomDest -Mode $Mode })
    return (New-RomInstallResult -Installed $placed -SteamSync ([bool]$Rule.SteamSync) -ManualNote (Get-RomExtNote -Rule $Rule -Paths $placed))
}

function Install-RomContainer {
    # xbox360 fallback: a GOD/XBLA container folder goes under <console>\<Rule.Sub>\<Title>.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    if (-not (Test-RomIsDir -Path $ContentPath) -or @(Get-RomContentFile -Path $ContentPath).Count -eq 0) {
        return (New-RomInstallFailure -Reason 'Nothing installable: no matching file and no content folder in the download.')
    }
    if (@(Get-DlArchiveSet -Path $ContentPath).Count -gt 0) { return (New-RomInstallFailure -Reason 'The download is still packed in an archive.') }
    Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_FILING
    $placed = Move-RomItem -Source $ContentPath -Dir (Join-Path $RomDest ([string]$Rule.Sub)) `
        -Name (Get-RomTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    return (New-RomInstallResult -Installed @($placed) -SteamSync ([bool]$Rule.SteamSync))
}

function Install-RomRpxDir {
    # wiiu fallback: the game directory is the parent of a `code` folder holding an .rpx.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $rpx = @(Get-RomContentFile -Path $ContentPath -Exts @('.rpx') | Where-Object { $_.Directory.Name -ieq 'code' } |
            Sort-Object { ($_.FullName -split '[\\/]').Count }, FullName) | Select-Object -First 1
    if (-not $rpx) { return (New-RomInstallFailure -Reason 'Nothing installable: no game file and no code\*.rpx folder in the download.') }
    Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_FILING
    $placed = Move-RomItem -Source $rpx.Directory.Parent.FullName -Dir $RomDest `
        -Name (Get-RomTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    return (New-RomInstallResult -Installed @($placed) -SteamSync ([bool]$Rule.SteamSync))
}

function Install-RomXexDir {
    # xbox360 fallback: the folder holding default.xex (else any .xex) becomes <console>\<Title>; a lone .xex is filed flat.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $xex = @(Get-RomContentFile -Path $ContentPath -Exts @('.xex') | Sort-Object { ($_.FullName -split '[\\/]').Count }, FullName)
    $pick = @(@($xex | Where-Object { $_.Name -ieq 'default.xex' }) + $xex) | Select-Object -First 1
    if (-not $pick) { return (Install-RomContainer -ContentPath $ContentPath -RomDest $RomDest -Title $Title -Rule $Rule -Mode $Mode -WorkDir $WorkDir -OnStep $OnStep) }
    Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_FILING
    if (-not (Test-RomIsDir -Path $ContentPath)) {
        return (New-RomInstallResult -Installed @(Move-RomFile -Source $pick.FullName -Dir $RomDest -Mode $Mode) -SteamSync ([bool]$Rule.SteamSync))
    }
    $placed = Move-RomItem -Source $pick.DirectoryName -Dir $RomDest -Name (Get-RomTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    return (New-RomInstallResult -Installed @($placed) -ManualNote $Rule.FolderNote -SteamSync $false)
}

function Install-RomManual {
    # Keeps the content as it is under <console>\<Title>\ (a lone file goes flat); the user finishes by hand.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    if (@(Get-RomContentFile -Path $ContentPath).Count -eq 0) { return (New-RomInstallFailure -Reason 'The download holds no files.') }
    Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_FILING
    $placed = if (Test-RomIsDir -Path $ContentPath) {
        Move-RomItem -Source $ContentPath -Dir $RomDest -Name (Get-RomTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode
    } else {
        Move-RomFile -Source $ContentPath -Dir $RomDest -Mode $Mode
    }
    return (New-RomInstallResult -Installed @($placed) -ManualNote $Rule.Note -SteamSync $false)
}

function Install-RomGameDir {
    # ps3: the directory holding PS3_GAME becomes <console>\<Title>.ps3; without one a .pkg/.iso is kept for hand install.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    $game = Find-RomMarkerDir -Path $ContentPath -Marker ([string]$Rule.Marker)
    if ($game) {
        Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_FILING
        $placed = Move-RomItem -Source $game -Dir $RomDest -Name (Get-RomTitleName -Title $Title -ContentPath $ContentPath) `
            -Suffix ([string]$Rule.Suffix) -Mode $Mode
        return (New-RomInstallResult -Installed @($placed) -SteamSync ([bool]$Rule.SteamSync))
    }
    if (@(Get-RomContentFile -Path $ContentPath -Exts @($Rule.ManualExts)).Count -gt 0) {
        return (Install-RomManual -ContentPath $ContentPath -RomDest $RomDest -Title $Title -Rule @{ Note = $Rule.ManualNote } `
                -Mode $Mode -WorkDir $WorkDir -OnStep $OnStep)
    }
    return (New-RomInstallFailure -Reason "No $($Rule.Marker) folder (and no $(@($Rule.ManualExts) -join '/') file) found in the download.")
}

function Install-RomGeneric {
    # Everything else: a lone file is filed as it is; a folder gives the files that make up the game.
    [CmdletBinding()]
    param($ContentPath, $RomDest, $Title, $Rule, $Mode, $WorkDir, [scriptblock]$OnStep)

    if (Test-RomIsDir -Path $ContentPath) {
        $root = $ContentPath
        $files = @(Get-RomGameFile -Folder $ContentPath)
    } else {
        $root = Split-Path -Parent $ContentPath
        $files = @(Get-Item -LiteralPath $ContentPath -Force)
    }
    if ($files.Count -eq 0) { return (New-RomInstallFailure -Reason 'No ROM file found in the download.') }
    Send-RomStep -OnStep $OnStep -Step $script:ROM_STEP_FILING
    $placed = @(Move-RomGame -File $files -Root $root -DestDir $RomDest -Name (Get-RomTitleName -Title $Title -ContentPath $ContentPath) -Mode $Mode)
    return (New-RomInstallResult -Installed $placed -SteamSync ([bool]$Rule.SteamSync))
}
