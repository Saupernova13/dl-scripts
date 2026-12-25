# The local-file side of a rom install: spotting and extracting archives, finding the ROM inside one,
# cleaning file names so Steam launch commands do not choke, and filing the ROM into its console folder.

function Find-RomFile {
    # The biggest ROM-shaped file under a folder; almost always the ROM.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Folder)

    return (Get-ChildItem -LiteralPath $Folder -Recurse -File |
            Where-Object { $script:ROM_EXTS -contains $_.Extension.ToLowerInvariant() } |
            Sort-Object Length -Descending | Select-Object -First 1)
}

function Get-SafeRomName {
    # Drops characters illegal in file names or that break Steam launches. SRM wraps each launch path in a
    # single-quoted string, so an apostrophe ("Lunatea's Veil") ends it early and the game will not boot.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Name)

    foreach ($character in @("'", '`', '<', '>', ':', '"', '/', '\', '|', '?', '*')) {
        $Name = $Name.Replace($character, '')
    }
    return (($Name -replace '\s+', ' ').Trim())
}

function Repair-CueFileRef {
    # Keeps a .cue's FILE "name" lines in step with data tracks renamed by Get-SafeRomName.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$CuePath)

    try {
        $changed = $false
        $lines = foreach ($line in @(Get-Content -LiteralPath $CuePath -ErrorAction Stop)) {
            $match = [regex]::Match($line, '^(?<pre>\s*FILE\s+")(?<f>[^"]+)(?<post>".*)$', 'IgnoreCase')
            if (-not $match.Success) { $line; continue }
            $safe = Get-SafeRomName -Name $match.Groups['f'].Value
            if ($safe -ne $match.Groups['f'].Value) { $changed = $true }
            $match.Groups['pre'].Value + $safe + $match.Groups['post'].Value
        }
        if ($changed) {
            Set-Content -LiteralPath $CuePath -Value $lines -Encoding ASCII
        }
    } catch {
        Write-DlLog -Level WARN -Message "Could not patch .cue references: $($_.Exception.Message)"
    }
}

function Move-RomToDest {
    # Moves one ROM into the console folder under a safe name, with a paired .cue/.bin; returns its path.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$SourcePath, [Parameter(Mandatory)][string]$DestDir)

    Initialize-DlDirectory -Path $DestDir | Out-Null
    $original = [System.IO.Path]::GetFileName($SourcePath)
    $name = Get-SafeRomName -Name $original
    $final = Join-Path $DestDir $name
    Move-Item -LiteralPath $SourcePath -Destination $final -Force -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $final)) { throw "ROM did not appear at destination: $final" }
    Write-DlLog -Level SUCCESS -Message "ROM saved to: $final"
    $extension = [System.IO.Path]::GetExtension($name).ToLowerInvariant()
    if ($extension -in '.bin', '.cue') {
        $pairExtension = if ($extension -eq '.bin') { '.cue' } else { '.bin' }
        $pair = [System.IO.Path]::ChangeExtension($SourcePath, $pairExtension)
        if (Test-Path -LiteralPath $pair) {
            $pairDest = Join-Path $DestDir (Get-SafeRomName -Name ([System.IO.Path]::GetFileName($pair)))
            Move-Item -LiteralPath $pair -Destination $pairDest -Force -ErrorAction SilentlyContinue
            $cue = if ($extension -eq '.cue') { $final } else { $pairDest }
            if (Test-Path -LiteralPath $cue) { Repair-CueFileRef -CuePath $cue }
        }
    }
    return $final
}

function Install-RomFromDownload {
    # Turns one completed download into an installed ROM and returns its path, or $null when nothing could be
    # installed. -NoExtract files the archive as downloaded. Cleanup always runs otherwise.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DownloadedPath,
        [Parameter(Mandatory)][string]$RomDest,
        [string]$WorkDir,
        [switch]$NoExtract,
        [scriptblock]$OnStep
    )

    if (-not (Test-Path -LiteralPath $DownloadedPath)) {
        Write-DlLog -Level ERROR -Message "Downloaded file not found at: $DownloadedPath"
        return $null
    }
    $report = { param($Step) if ($OnStep) { & $OnStep $Step } }
    if ($NoExtract -or -not (Get-DlArchiveType -Path $DownloadedPath)) {
        & $report 'filing'
        return (Move-RomToDest -SourcePath $DownloadedPath -DestDir $RomDest)
    }
    if (-not $WorkDir) { $WorkDir = [System.IO.Path]::GetDirectoryName($DownloadedPath) }
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($DownloadedPath)
    $extractDir = Join-Path (Join-Path $WorkDir 'extracted') ('{0}_{1}' -f $stem, [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        & $report 'extracting'
        Expand-DlArchive -Path $DownloadedPath -Destination $extractDir
        $rom = Find-RomFile -Folder $extractDir
        if (-not $rom) {
            Write-DlLog -Level WARN -Message 'No ROM file found after extraction.'
            return $null
        }
        & $report 'filing'
        return (Move-RomToDest -SourcePath $rom.FullName -DestDir $RomDest)
    } finally {
        Remove-Item -LiteralPath $DownloadedPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-RomEmptyDirectory -Path (Join-Path $WorkDir 'extracted')
    }
}

function Remove-RomEmptyDirectory {
    # Removes a folder only when nothing is left in it.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if ((Test-Path -LiteralPath $Path -PathType Container) -and -not @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    }
}
