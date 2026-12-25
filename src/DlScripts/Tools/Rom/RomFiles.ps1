# The local-file side of a rom install: finding the files that make up a game, cleaning file names so Steam launch
# commands do not choke, filing the game into its console folder, and clearing what is left of a download.

# A readme, cover or .nfo is smaller; anything bigger that was not filed is kept, not deleted.
$script:ROM_LEFTOVER_MIN_BYTES = 1MB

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

function Get-RomGameFile {
    # The files that make up the game under a folder: every sheet with the tracks beside it, else every file
    # that shares the extension of the biggest ROM-shaped one (that keeps disc 2, disk B...).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Folder)

    $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force | Where-Object { -not $_.Name.StartsWith('._') } | Sort-Object FullName)
    $sheets = @($files | Where-Object { $script:ROM_SHEET_EXTS -contains $_.Extension.ToLowerInvariant() })
    if ($sheets.Count -gt 0) {
        $folders = @($sheets | ForEach-Object { $_.DirectoryName })
        $wanted = @($script:ROM_SHEET_EXTS) + @($script:ROM_TRACK_EXTS)
        return @($files | Where-Object { $folders -contains $_.DirectoryName -and $wanted -contains $_.Extension.ToLowerInvariant() })
    }
    $biggest = @($files | Where-Object { $script:ROM_EXTS -contains $_.Extension.ToLowerInvariant() } | Sort-Object Length -Descending) | Select-Object -First 1
    if (-not $biggest) { return @() }
    return @($files | Where-Object { $_.Extension -ieq $biggest.Extension })
}

function Repair-RomSheet {
    # Keeps a .cue or .gdi in step with tracks renamed by Get-SafeRomName, in the sheet's own encoding.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if ([System.IO.Path]::GetExtension($Path).ToLowerInvariant() -notin '.cue', '.gdi') { return }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $encoding = New-Object System.Text.UTF8Encoding($false, $true)
    try {
        $text = $encoding.GetString($bytes)
    } catch {
        $encoding = [System.Text.Encoding]::GetEncoding(28591)
        $text = $encoding.GetString($bytes)
    }
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ param($Match) $Match.Groups['pre'].Value + (Get-SafeRomName -Name $Match.Groups['name'].Value) }
    $fixed = [regex]::Replace($text, '(?im)^(?<pre>\s*(?:FILE|\d+\s+\d+\s+\d+\s+\d+)\s+")(?<name>[^"\r\n]+)', $evaluator)
    if ($fixed -cne $text) { [System.IO.File]::WriteAllBytes($Path, $encoding.GetBytes($fixed)) }
}

function Move-RomGame {
    <#
    .SYNOPSIS
    Files a game's files into DestDir under safe names and returns what an emulator opens: the sheets, else every file.
    .DESCRIPTION
    Files go flat, replacing a same-named file. They go into DestDir\<Name> instead when two share a safe name
    (each then keeps its sub-folder path under Root) or when one is nameless (Track 01, disc, eboot): the next
    game's would overwrite it. Copy mode never touches the source.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][System.IO.FileInfo[]]$File,
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$DestDir,
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('move', 'copy')][string]$Mode = 'move'
    )

    $safe = @($File | ForEach-Object { (Get-SafeRomName -Name $_.Name).ToLowerInvariant() })
    $shared = @($safe | Select-Object -Unique).Count -lt $safe.Count
    $nameless = @($File | Where-Object { $_.BaseName -match $script:ROM_NAMELESS_RX }).Count -gt 0
    $target = if ($shared -or $nameless) { Join-Path $DestDir $Name } else { $DestDir }
    $rootLength = $Root.TrimEnd('\', '/').Length
    $placed = @()
    foreach ($item in $File) {
        $folder = $target
        if ($shared) {
            foreach ($segment in @($item.DirectoryName.Substring($rootLength) -split '[\\/]' | Where-Object { $_ })) {
                $folder = Join-Path $folder (Get-SafeRomName -Name $segment)
            }
        }
        Initialize-DlDirectory -Path $folder | Out-Null
        $path = Join-Path $folder (Get-SafeRomName -Name $item.Name)
        if ($Mode -eq 'copy') { Copy-Item -LiteralPath $item.FullName -Destination $path -Force -ErrorAction Stop }
        else { Move-Item -LiteralPath $item.FullName -Destination $path -Force -ErrorAction Stop }
        $placed += $path
    }
    $sheets = @($placed | Where-Object { $script:ROM_SHEET_EXTS -contains [System.IO.Path]::GetExtension($_).ToLowerInvariant() })
    foreach ($sheet in $sheets) { Repair-RomSheet -Path $sheet }
    $opens = if ($sheets.Count -gt 0) { $sheets } else { $placed }
    foreach ($path in $opens) { Write-DlLog -Level SUCCESS -Message "ROM saved to: $path" }
    return @($opens)
}

function Get-RomLeftover {
    # The files under Path big enough to be part of a game; empty when Path is missing.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    return @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force | Where-Object { $_.Length -ge $script:ROM_LEFTOVER_MIN_BYTES })
}

function Remove-RomLeftover {
    # Deletes Path and returns ''; when a big file is still in it, deletes nothing and returns a sentence saying so.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $left = @(Get-RomLeftover -Path $Path)
    if ($left.Count -eq 0) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        return ''
    }
    $note = "$($left.Count) file(s) were not filed and are kept in ${Path}: $(($left | ForEach-Object { $_.Name }) -join ', ')"
    Write-DlLog -Level WARN -Message $note
    return $note
}
