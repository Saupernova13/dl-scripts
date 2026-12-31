# dl rom --to ps5, the rules: what a torrent holds that the PS5 can use and where it goes. Pure, no I/O.

$script:ROM_PS5_DOWNLOAD_DIR = '/data/torrents'
$script:ROM_PS5_IMAGE_EXTS = @('.ffpkg', '.exfat', '.ffpfs', '.ffpfsc')
$script:ROM_PS5_PORPOISE_EXTS = @('.rvz', '.iso', '.gcm', '.wbfs', '.ciso', '.gcz', '.wia', '.wad')
$script:ROM_PS5_ARCHIVE_EXTS = @('.7z', '.zip', '.rar')
# Room an unpacked .nsp needs, as a multiple of its .nsz.
$script:ROM_PS5_NSZ_RATIO = 1.6

# Platform folder -> the extensions that are installed or moved, and the console folder they are moved into.
$script:ROM_PS5_RULES = [ordered]@{
    'ps4'    = @{ Install = @('.pkg'); Move = $script:ROM_PS5_IMAGE_EXTS; Dir = '/data/homebrew' }
    'ps5'    = @{ Install = @('.pkg'); Move = $script:ROM_PS5_IMAGE_EXTS; Dir = '/data/homebrew' }
    'ps3'    = @{ Install = @(); Move = @('.iso'); Dir = '/data/homebrew/PPSA99303/rpcs3/games' }
    'switch' = @{ Install = @(); Move = @('.nsp', '.xci', '.nsz'); Dir = '/data/prosperoeden/roms' }
    'ps2'    = @{ Install = @(); Move = @('.iso', '.chd', '.cso', '.zso'); Dir = '/data/PCSX2/games' }
    'psp'    = @{ Install = @(); Move = @('.iso', '.cso', '.chd'); Dir = '/data/homebrew/PPSA99131/memstick/PSP/GAME' }
    'gc'     = @{ Install = @(); Move = $script:ROM_PS5_PORPOISE_EXTS; Dir = '/data/porpoise/games' }
    'wii'    = @{ Install = @(); Move = $script:ROM_PS5_PORPOISE_EXTS; Dir = '/data/porpoise/games' }
}

function Get-RomPs5Extension {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Name)

    return [System.IO.Path]::GetExtension($Name).ToLowerInvariant()
}

function New-RomPs5Item {
    [CmdletBinding()]
    param([string]$Action, [string]$Source, [string]$Target = '')

    return @{ action = $Action; source = $Source; target = $Target; status = 'pending' }
}

function Get-RomPs5GameFolder {
    # The shallowest folder of the torrent that holds a PS3_GAME folder, or ''.
    [CmdletBinding()]
    [OutputType([string])]
    param([string[]]$Path)

    $best = $null
    foreach ($entry in $Path) {
        $parts = @($entry -split '/')
        for ($i = 1; $i -lt $parts.Count - 1; $i++) {
            if ($parts[$i] -eq 'PS3_GAME' -and ($null -eq $best -or $i -lt $best.Count)) { $best = @($parts[0..($i - 1)]); break }
        }
    }
    return ($best -join '/')
}

function Get-RomPs5FileItem {
    # One item per usable file of the largest one's kind (install, or move/unpack).
    [CmdletBinding()]
    param([hashtable]$Rule, [string]$Title, [object[]]$File, [string]$LargestExt)

    if ($Rule.Install -contains $LargestExt) {
        return @($File | Where-Object { $Rule.Install -contains (Get-RomPs5Extension -Name $_.name) } | ForEach-Object { New-RomPs5Item -Action install -Source $_.name })
    }
    if ($Rule.Move -notcontains $LargestExt) { return @() }
    $wanted = @($File | Where-Object { $Rule.Move -contains (Get-RomPs5Extension -Name $_.name) })
    $dir = [string]$Rule.Dir
    # Several Switch files (game, update, DLC) get a folder of their own.
    if ($dir -eq $script:ROM_PS5_RULES['switch'].Dir -and $wanted.Count -gt 1) { $dir = "$dir/$(Get-SafeRomName -Name $Title)" }
    foreach ($entry in $wanted) {
        $leaf = @($entry.name -split '/')[-1]
        if ((Get-RomPs5Extension -Name $leaf) -eq '.nsz') {
            New-RomPs5Item -Action unpack -Source $entry.name -Target "$dir/$($leaf.Substring(0, $leaf.Length - 4)).nsp"
        } else {
            New-RomPs5Item -Action move -Source $entry.name -Target "$dir/$leaf"
        }
    }
}

function Get-RomPs5Refusal {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Platform, [string[]]$Path, [string]$Extension)

    $package = $Platform -in 'ps4', 'ps5'
    $hint = 'Pick another one from --list'
    if ($package) { $hint += ' (on PS5, [FPKG] entries are installer files)' }
    if ($package -and @($Path | Where-Object { $_ -match '(^|/)sce_sys/' }).Count -gt 0) {
        return "This release is a game folder, not an installer, which dl cannot put on the PS5. $hint."
    }
    $verb = if ($script:ROM_PS5_ARCHIVE_EXTS -contains $Extension) { 'unpack' } else { 'use' }
    $what = if ($Extension) { "a $Extension file" } else { 'a file without an extension' }
    return "This release is $what, which the PS5 cannot $verb. $hint."
}

function Get-RomPs5Plan {
    <#
    .SYNOPSIS
    What to do with a torrent's files on the PS5: @{ Items; Reason; NeedBytes }.
    .DESCRIPTION
    -Files have name (the path inside the torrent) and length. The largest file must be covered, else there
    are no items and Reason says why the release cannot be used. NeedBytes is the room the whole torrent and
    what is made from it need.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Platform,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Files
    )

    if ($Files.Count -eq 0) { return @{ Items = @(); Reason = 'The torrent lists no files.'; NeedBytes = [long]0 } }
    $rule = $script:ROM_PS5_RULES[$Platform]
    $largest = @($Files | Sort-Object { [long]$_.length } -Descending)[0]
    $extension = Get-RomPs5Extension -Name $largest.name
    $names = @($Files | ForEach-Object { [string]$_.name })
    $folder = if ($Platform -eq 'ps3') { Get-RomPs5GameFolder -Path $names } else { '' }
    if ($folder) {
        $items = @()
        if (([string]$largest.name).StartsWith("$folder/")) { $items = @(New-RomPs5Item -Action move -Source $folder -Target "$($rule.Dir)/$(@($folder -split '/')[-1])") }
    } else {
        $items = @(Get-RomPs5FileItem -Rule $rule -Title $Title -File $Files -LargestExt $extension)
    }
    if ($items.Count -eq 0) { return @{ Items = @(); Reason = (Get-RomPs5Refusal -Platform $Platform -Path $names -Extension $extension); NeedBytes = [long]0 } }
    $extra = @{ install = 1.0; unpack = $script:ROM_PS5_NSZ_RATIO }
    $need = [double]0
    foreach ($file in $Files) { $need += [long]$file.length }
    foreach ($item in $items) {
        if (-not $extra.ContainsKey($item.action)) { continue }
        $need += $extra[$item.action] * [long](@($Files | Where-Object { $_.name -ceq $item.source })[0].length)
    }
    return @{ Items = $items; Reason = ''; NeedBytes = [long]$need }
}

function Get-RomPs5Rename {
    <#
    .SYNOPSIS
    The renames, in order, that leave every part of the .pkg paths with only [A-Za-z0-9._-]: @{ Path; Name }.
    .DESCRIPTION
    The installer takes no other characters. -Path is every file of the torrent: only .pkg paths are made safe,
    the rest count as names already taken. A parent comes before its children, whose Path already has its new name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Path)

    $current = @($Path)
    $steps = @()
    for ($index = 0; $index -lt $current.Count; $index++) {
        if ((Get-RomPs5Extension -Name $current[$index]) -ne '.pkg') { continue }
        for ($depth = 0; $depth -lt @($current[$index] -split '/').Count; $depth++) {
            $parts = @($current[$index] -split '/')
            if ($parts[$depth] -cnotmatch '[^A-Za-z0-9._-]') { continue }
            $parent = if ($depth -gt 0) { ($parts[0..($depth - 1)] -join '/') + '/' } else { '' }
            $taken = @($current | Where-Object { $_.StartsWith($parent, [System.StringComparison]::Ordinal) } | ForEach-Object { @($_ -split '/')[$depth] })
            $name = $parts[$depth] -creplace '[^A-Za-z0-9._-]+', '_'
            while ($taken -contains $name) { $name = "_$name" }
            $old = $parent + $parts[$depth]
            $steps += @{ Path = $old; Name = $name }
            $current = @($current | ForEach-Object {
                    if ($_ -ceq $old -or $_.StartsWith("$old/", [System.StringComparison]::Ordinal)) { $parent + $name + $_.Substring($old.Length) } else { $_ }
                })
        }
    }
    return $steps
}
