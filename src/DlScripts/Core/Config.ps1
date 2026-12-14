# The effective config: registered defaults with the user's config.json laid over them. Loading
# never writes (ADR 0007).
#
# Mutable state: DL_CONFIG_CACHE holds the merged result for this process.

$script:DL_CONFIG_FILE_NAME = 'config.json'
$script:DL_CONFIG_JSON_DEPTH = 10
$script:DL_CONFIG_CACHE = @{ State = $null }

function Get-DlConfigPath {
    <#
    .SYNOPSIS
    The path of the user's config file.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return Join-Path (Get-DlConfigRoot) $script:DL_CONFIG_FILE_NAME
}

function Clear-DlConfigCache {
    <#
    .SYNOPSIS
    Forgets the merged config so the next read reloads the file. Tests use it.
    #>
    [CmdletBinding()]
    param()

    $script:DL_CONFIG_CACHE.State = $null
}

function Read-DlConfigFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }
    try {
        $parsed = Read-DlTextFile -Path $Path | ConvertFrom-Json
    } catch {
        throw "Config file '$Path' could not be parsed: $($_.Exception.Message)"
    }
    if ($parsed -isnot [pscustomobject]) {
        throw "Config file '$Path' must hold a JSON object."
    }
    return $parsed
}

function Merge-DlConfigSection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][string]$Section,
        [Parameter(Mandatory)]$Overrides
    )

    foreach ($entry in $Overrides.PSObject.Properties) {
        if (-not $State.Sections[$Section].Contains($entry.Name)) {
            Write-DlLog -Level WARN -Message "config.json: unknown key '$Section.$($entry.Name)' ignored."
            continue
        }
        $State.Sections[$Section][$entry.Name] = $entry.Value
        $State.Sources["$Section.$($entry.Name)"] = 'file'
    }
}

function Merge-DlConfigFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)]$FileContent
    )

    foreach ($section in $FileContent.PSObject.Properties) {
        if (-not $State.Sections.Contains($section.Name)) {
            Write-DlLog -Level WARN -Message "config.json: unknown section '$($section.Name)' ignored."
        } elseif ($section.Value -isnot [pscustomobject]) {
            Write-DlLog -Level WARN -Message "config.json: section '$($section.Name)' must be an object, ignored."
        } else {
            Merge-DlConfigSection -State $State -Section $section.Name -Overrides $section.Value
        }
    }
}

function Get-DlConfigState {
    [CmdletBinding()]
    param()

    $cached = $script:DL_CONFIG_CACHE.State
    if ($cached) {
        return $cached
    }
    $state = @{ Sections = [ordered]@{}; Sources = @{} }
    $defaults = Get-DlConfigDefaults
    foreach ($section in $defaults.Keys) {
        $state.Sections[$section] = [ordered]@{}
        foreach ($key in $defaults[$section].Keys) {
            $state.Sections[$section][$key] = $defaults[$section][$key]
            $state.Sources["$section.$key"] = 'default'
        }
    }
    $fileContent = Read-DlConfigFile -Path (Get-DlConfigPath)
    if ($fileContent) {
        Merge-DlConfigFile -State $state -FileContent $fileContent
    }
    $script:DL_CONFIG_CACHE.State = $state
    return $state
}

function Get-DlConfig {
    <#
    .SYNOPSIS
    Returns the effective config: every section, or the keys of one -Section. Treat the result as read-only.
    #>
    [CmdletBinding()]
    param([string]$Section)

    $values = (Get-DlConfigState).Sections
    if (-not $Section) {
        return $values
    }
    if (-not $values.Contains($Section)) {
        throw (New-Object System.ArgumentException("Unknown config section '$Section'."))
    }
    return $values[$Section]
}

function Get-DlConfigReport {
    <#
    .SYNOPSIS
    Returns one row per config key: Key ('section.key'), Value and Source ('default' or 'file').
    #>
    [CmdletBinding()]
    param()

    $state = Get-DlConfigState
    foreach ($section in $state.Sections.Keys) {
        foreach ($key in $state.Sections[$section].Keys) {
            [pscustomobject]@{
                PSTypeName = 'DlScripts.ConfigRow'
                Key        = "$section.$key"
                Value      = $state.Sections[$section][$key]
                Source     = $state.Sources["$section.$key"]
            }
        }
    }
}

function New-DlConfigFile {
    <#
    .SYNOPSIS
    Writes a starter config.json holding every default and returns its path. Refuses to overwrite without -Force.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([switch]$Force)

    $path = Get-DlConfigPath
    if ((Test-Path -LiteralPath $path) -and -not $Force) {
        throw "Config file '$path' already exists. Use -Force to overwrite it."
    }
    $json = ConvertTo-Json -InputObject (Get-DlConfigDefaults) -Depth $script:DL_CONFIG_JSON_DEPTH
    Write-DlTextFile -Path $path -Content $json
    Clear-DlConfigCache
    return $path
}
