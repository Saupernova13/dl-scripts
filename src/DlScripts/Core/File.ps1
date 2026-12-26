# Small file helpers shared by the log, config and job store code. Every file this module writes
# is UTF-8 without a byte order mark, and reads never block a writer that replaces the file.

$script:DL_UTF8_NO_BOM = New-Object System.Text.UTF8Encoding($false)

function Initialize-DlDirectory {
    <#
    .SYNOPSIS
    Creates a directory when it is missing and returns its path.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    return $Path
}

function Write-DlTextFile {
    <#
    .SYNOPSIS
    Writes or appends text as UTF-8 without a byte order mark, creating the folder when needed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [switch]$Append
    )

    Initialize-DlDirectory -Path (Split-Path -Parent $Path) | Out-Null
    if ($Append) {
        [System.IO.File]::AppendAllText($Path, $Content, $script:DL_UTF8_NO_BOM)
    } else {
        [System.IO.File]::WriteAllText($Path, $Content, $script:DL_UTF8_NO_BOM)
    }
}

function Read-DlTextFile {
    <#
    .SYNOPSIS
    Reads a whole UTF-8 file without locking out a writer that replaces or appends to it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    try {
        $reader = New-Object System.IO.StreamReader($stream, $script:DL_UTF8_NO_BOM)
        return $reader.ReadToEnd()
    } finally {
        $stream.Dispose()
    }
}

function Get-DlFileLength {
    <#
    .SYNOPSIS
    Returns a file's length in bytes, or 0 when it does not exist.
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [long]0
    }
    return [long](Get-Item -LiteralPath $Path).Length
}

function Test-DlPathInside {
    <#
    .SYNOPSIS
    True when -Path is strictly inside the folder -Root (not the folder itself), after resolving "." and "..".
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Root
    )

    $separators = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $folder = [System.IO.Path]::GetFullPath($Root).TrimEnd($separators) + [System.IO.Path]::DirectorySeparatorChar
    $comparison = if (Test-DlWindows) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    $full = [System.IO.Path]::GetFullPath($Path)
    return ($full.Length -gt $folder.Length -and $full.StartsWith($folder, $comparison))
}
