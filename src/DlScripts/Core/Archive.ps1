# Zip archives on System.IO.Compression. An entry never lands outside the destination folder.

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
