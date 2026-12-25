# Archives. Zip files on System.IO.Compression: reading and unpacking (an entry never lands outside the destination folder)
# and writing. Any archive: its type by signature, the set of volumes a split archive is made of, and unpacking
# with 7-Zip (the built-in zip reader when 7-Zip is absent).

# Magic numbers, most specific first. One table says both "is this really an archive?" and "which extractor does it need?".
$script:DL_ARCHIVE_SIGNATURES = @(
    @{ Type = 'zip'; Hex = @('504B0304', '504B0506', '504B0708') }
    @{ Type = '7z'; Hex = @('377ABCAF271C') }
    @{ Type = 'rar'; Hex = @('526172211A07') }
)

$script:DL_ZIP_JUNK_PREFIX = '__MACOSX/'
$script:DL_ZIP_JUNK_NAME = '._*'

function Test-DlZipEntryWanted {
    # A real file entry (not a folder, not macOS resource-fork junk) whose extension passes -Filter.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]$Entry,
        [string[]]$Filter
    )

    if (-not $Entry.Name -or $Entry.Name -like $script:DL_ZIP_JUNK_NAME -or $Entry.FullName.StartsWith($script:DL_ZIP_JUNK_PREFIX)) {
        return $false
    }
    if (-not $Filter) {
        return $true
    }
    return ($Filter -contains [System.IO.Path]::GetExtension($Entry.Name).ToLowerInvariant())
}

function Open-DlZip {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    return [System.IO.Compression.ZipFile]::OpenRead($Path)
}

function Get-DlZipEntryName {
    <#
    .SYNOPSIS
    Lists the names of the files in a zip (folders and macOS junk left out), optionally only those with the given extensions.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$Filter
    )

    $zip = Open-DlZip -Path $Path
    try {
        return @($zip.Entries | Where-Object { Test-DlZipEntryWanted -Entry $_ -Filter $Filter } | ForEach-Object { $_.FullName })
    } finally {
        $zip.Dispose()
    }
}

function Get-DlZipTarget {
    # Where an entry goes, or a throw when that is outside -Root (a zip-slip name such as ../../x).
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Entry,
        [Parameter(Mandatory)][string]$Root,
        [switch]$Flatten
    )

    $relative = if ($Flatten) { ConvertTo-DlSafeName -Text $Entry.Name } else { $Entry.FullName }
    $target = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($Root, $relative))
    $prefix = $Root.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $comparison = if (Test-DlWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    if (-not $target.StartsWith($prefix, $comparison)) {
        throw "Archive entry '$($Entry.FullName)' would be written outside '$Root'."
    }
    return $target
}

function Copy-DlZipEntry {
    # Writes one entry through a .part file; an existing file of the same size is left alone ($null).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Entry,
        [Parameter(Mandatory)][string]$Target
    )

    if ((Get-DlFileLength -Path $Target) -eq $Entry.Length -and (Test-Path -LiteralPath $Target)) {
        return
    }
    Initialize-DlDirectory -Path (Split-Path -Parent $Target) | Out-Null
    $source = $Entry.Open()
    try {
        $sink = [System.IO.File]::Create("$Target.part")
        try {
            $source.CopyTo($sink)
        } finally {
            $sink.Dispose()
        }
        Move-Item -LiteralPath "$Target.part" -Destination $Target -Force
    } finally {
        $source.Dispose()
        Remove-Item -LiteralPath "$Target.part" -Force -ErrorAction SilentlyContinue
    }
    return $Target
}

function Expand-DlZipArchive {
    <#
    .SYNOPSIS
    Unpacks a zip into -Destination and returns the paths of the files it wrote.
    .DESCRIPTION
    -Filter keeps only entries with these extensions (such as '.cbz'). -Flatten drops the entry
    folders, so every file lands directly in the destination under a safe name. Folders, macOS
    junk (__MACOSX, ._*) and files that already exist with the same size are skipped. If any
    entry would land outside the destination this throws before writing anything. The zip itself
    is left in place.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Destination,
        [string[]]$Filter,
        [switch]$Flatten
    )

    $root = [System.IO.Path]::GetFullPath($Destination)
    $zip = Open-DlZip -Path $Path
    try {
        $entries = @($zip.Entries | Where-Object { Test-DlZipEntryWanted -Entry $_ -Filter $Filter })
        $targets = @($entries | ForEach-Object { Get-DlZipTarget -Entry $_ -Root $root -Flatten:$Flatten })
        $written = @(for ($i = 0; $i -lt $entries.Count; $i++) { Copy-DlZipEntry -Entry $entries[$i] -Target $targets[$i] })
    } finally {
        $zip.Dispose()
    }
    return $written
}

function Write-DlZipEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Zip,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][AllowNull()]$Bytes,
        [Parameter(Mandatory)]$Level
    )

    if ($null -eq $Bytes) {
        throw "Zip entry '$Name' has no data."
    }
    $stream = $Zip.CreateEntry($Name, $Level).Open()
    try {
        $stream.Write($Bytes, 0, $Bytes.Length)
    } finally {
        $stream.Dispose()
    }
}

function Save-DlZipArchive {
    <#
    .SYNOPSIS
    Writes a zip of in-memory entries to -Path through a .part file, so the file never appears half-written.
    .DESCRIPTION
    -Entries maps entry name to bytes; use [ordered] when the order matters (a .cbz wants its
    pages in reading order). -Store skips compression, right for images that are compressed already.
    The folder is created when missing. On any failure the .part file is removed and nothing is
    left at -Path.
    .PARAMETER Path
    The zip file to write, such as a .cbz.
    .PARAMETER Entries
    An ordered dictionary of entry name to byte array.
    .PARAMETER Store
    Store the entries without compressing them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Entries,
        [switch]$Store
    )

    Add-Type -AssemblyName System.IO.Compression
    Initialize-DlDirectory -Path (Split-Path -Parent $Path) | Out-Null
    $part = "$Path.part"
    $level = if ($Store) { [System.IO.Compression.CompressionLevel]::NoCompression } else { [System.IO.Compression.CompressionLevel]::Optimal }
    $file = $null
    $zip = $null
    try {
        $file = [System.IO.File]::Open($part, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
        $zip = New-Object System.IO.Compression.ZipArchive($file, [System.IO.Compression.ZipArchiveMode]::Create, $false)
        foreach ($name in $Entries.Keys) {
            Write-DlZipEntry -Zip $zip -Name ([string]$name) -Bytes $Entries[$name] -Level $level
        }
        $zip.Dispose()
        $zip = $null
        $file.Dispose()
        $file = $null
        Move-Item -LiteralPath $part -Destination $Path -Force
    } catch {
        if ($zip) { $zip.Dispose() }
        if ($file) { $file.Dispose() }
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        throw
    }
}

function Get-DlArchiveType {
    # 'zip' | '7z' | 'rar' by signature, '' when the file is not an archive (or is missing, empty or unreadable).
    # Never guessed from the extension: a ROM named .zip that is not one has to be filed, not unpacked.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $buffer = New-Object byte[] 8
            $count = $stream.Read($buffer, 0, 8)
        } finally {
            $stream.Dispose()
        }
    } catch {
        return ''
    }
    if ($count -le 0) { return '' }
    $hex = ($buffer[0..($count - 1)] | ForEach-Object { $_.ToString('X2') }) -join ''
    foreach ($signature in $script:DL_ARCHIVE_SIGNATURES) {
        foreach ($prefix in $signature.Hex) {
            if ($hex.StartsWith($prefix)) { return $signature.Type }
        }
    }
    return ''
}

function Get-DlArchiveVolume {
    # Which archive a file name belongs to (Key) and its place in it (Number); a plain name is a set of one.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    if ($Name -match '^(.+)\.part(\d+)\.rar$') { return @{ Key = "$($Matches[1]).rar"; Number = [int]$Matches[2] } }
    # Old style: .rar is volume 1, .r00 volume 2.
    if ($Name -match '^(.+)\.r(\d{2,3})$') { return @{ Key = "$($Matches[1]).rar"; Number = [int]$Matches[2] + 2 } }
    if ($Name -match '^(.+\.(?:7z|zip))\.(\d{3})$') { return @{ Key = $Matches[1]; Number = [int]$Matches[2] } }
    return @{ Key = $Name; Number = 1 }
}

function Get-DlArchiveSet {
    <#
    .SYNOPSIS
    The archives in a file or folder (searched recursively): one object per archive with First (its lowest volume) and Files (every volume, in order).
    .DESCRIPTION
    Volumes of one archive share a folder and a key (see Get-DlArchiveVolume). A group counts only when its
    lowest volume has an archive signature, so a stray .r00 or a raw .001 file is not an archive.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $files = if (Test-Path -LiteralPath $Path -PathType Leaf) { @(Get-Item -LiteralPath $Path -Force) }
    else { @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue) }
    $groups = @{}
    foreach ($file in $files) {
        $volume = Get-DlArchiveVolume -Name $file.Name
        $id = ($file.DirectoryName + '|' + $volume.Key).ToLowerInvariant()
        if (-not $groups.ContainsKey($id)) { $groups[$id] = @() }
        $groups[$id] += [pscustomobject]@{ Path = $file.FullName; Number = $volume.Number }
    }
    $sets = foreach ($id in $groups.Keys) {
        $ordered = @($groups[$id] | Sort-Object Number, Path)
        if (Get-DlArchiveType -Path $ordered[0].Path) {
            [pscustomobject]@{ First = $ordered[0].Path; Files = @($ordered | ForEach-Object { $_.Path }) }
        }
    }
    return @($sets | Sort-Object First)
}

function Expand-DlArchive {
    # Unpacks an archive into Destination: 7-Zip for every format, the built-in zip reader when 7-Zip is absent.
    # For a split archive give its first volume.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Destination)

    $type = Get-DlArchiveType -Path $Path
    if (-not $type) { throw "'$([System.IO.Path]::GetFileName($Path))' is not a zip, 7z or rar archive." }
    Initialize-DlDirectory -Path $Destination | Out-Null
    Write-DlLog -Level INFO -Message "Extracting the .$type archive"
    $sevenZip = $null
    try {
        $sevenZip = Find-DlNativeTool -Name '7z'
    } catch {
        if ($type -ne 'zip') { throw "7-Zip is required to extract .$type archives: $($_.Exception.Message)" }
    }
    if ($sevenZip) {
        $run = Invoke-DlNativeTool -Path $sevenZip -ArgumentList @('x', "-o$Destination", '-y', $Path)
        if ($run.ExitCode -ne 0) {
            $detail = @($run.StdErr -split '\r?\n' | Where-Object { $_.Trim() }) | Select-Object -First 1
            throw ("7z exited with code $($run.ExitCode)" + $(if ($detail) { ": $detail" } else { '' }))
        }
        return
    }
    Write-DlLog -Level WARN -Message '7z not found; using the built-in zip reader'
    [void](Expand-DlZipArchive -Path $Path -Destination $Destination)
}
