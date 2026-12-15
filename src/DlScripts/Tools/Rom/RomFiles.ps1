# The local-file side of a rom install: spotting and extracting archives, finding the ROM inside one,
# cleaning file names so Steam launch commands do not choke, and filing the ROM into its console folder.

function Get-RomFileHeaderHex {
    # The leading bytes of a file as upper-case hex; '' when unreadable.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path, [int]$Length = 8)

    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $buffer = New-Object byte[] $Length
            $count = $stream.Read($buffer, 0, $Length)
        } finally {
            $stream.Dispose()
        }
        if ($count -le 0) { return '' }
        return (($buffer[0..($count - 1)] | ForEach-Object { $_.ToString('X2') }) -join '')
    } catch {
        return ''
    }
}

function Get-RomArchiveType {
    # 'zip' | '7z' | 'rar' by signature, '' when the file is not an archive. Never guessed from the
    # extension: a ROM named .zip that is not one has to be filed, not extracted.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $hex = Get-RomFileHeaderHex -Path $Path
    foreach ($signature in $script:ROM_ARCHIVE_SIGNATURES) {
        foreach ($prefix in $signature.Hex) {
            if ($hex -and $hex.StartsWith($prefix)) { return $signature.Type }
        }
    }
    return ''
}

function Expand-RomArchive {
    # Unpacks an archive into OutDir: 7-Zip for every format, the built-in zip reader when 7-Zip is absent.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ArchivePath, [Parameter(Mandatory)][string]$OutDir)

    Initialize-DlDirectory -Path $OutDir | Out-Null
    $type = Get-RomArchiveType -Path $ArchivePath
    Write-DlLog -Level INFO -Message "Extracting the .$type archive"
    $sevenZip = $null
    try {
        $sevenZip = Find-DlNativeTool -Name '7z'
    } catch {
        if ($type -ne 'zip') { throw "7-Zip is required to extract .$type archives: $($_.Exception.Message)" }
    }
    if ($sevenZip) {
        $run = Invoke-DlNativeTool -Path $sevenZip -ArgumentList @('x', "-o$OutDir", '-y', $ArchivePath)
        if ($run.ExitCode -ne 0) { throw "7z exited with code $($run.ExitCode)" }
        return
    }
    Write-DlLog -Level WARN -Message '7z not found; using the built-in zip reader'
    [void](Expand-DlZipArchive -Path $ArchivePath -Destination $OutDir)
}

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
    if ($NoExtract -or -not (Get-RomArchiveType -Path $DownloadedPath)) {
        & $report 'filing'
        return (Move-RomToDest -SourcePath $DownloadedPath -DestDir $RomDest)
    }
    if (-not $WorkDir) { $WorkDir = [System.IO.Path]::GetDirectoryName($DownloadedPath) }
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($DownloadedPath)
    $extractDir = Join-Path (Join-Path $WorkDir 'extracted') ('{0}_{1}' -f $stem, [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        & $report 'extracting'
        Expand-RomArchive -ArchivePath $DownloadedPath -OutDir $extractDir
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
