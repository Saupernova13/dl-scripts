# The one place that knows which OS this is and where per-user folders live. DL_CONFIG_HOME and
# DL_DATA_HOME override the config and data roots (tests, portable installs).

$script:DL_APP_FOLDER = 'dlScripts'

function Test-DlWindows {
    <#
    .SYNOPSIS
    True on Windows. The only OS check in the module.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT)
}

function Get-DlUtcNow {
    <#
    .SYNOPSIS
    The current time in UTC. Tests mock this.
    #>
    [CmdletBinding()]
    [OutputType([datetime])]
    param()

    return [datetime]::UtcNow
}

function Get-DlHomeDir {
    <#
    .SYNOPSIS
    The user's home folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return [Environment]::GetFolderPath('UserProfile')
}

function Get-DlPlatformRoot {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$XdgVariable,
        [Parameter(Mandatory)][string]$XdgDefault
    )

    if (Test-DlWindows) {
        return Join-Path $env:LOCALAPPDATA $script:DL_APP_FOLDER
    }
    $base = [Environment]::GetEnvironmentVariable($XdgVariable)
    if (-not $base) {
        $base = Join-Path (Get-DlHomeDir) $XdgDefault
    }
    return Join-Path $base $script:DL_APP_FOLDER
}

function Get-DlConfigRoot {
    <#
    .SYNOPSIS
    The folder holding config.json and credentials, created when missing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:DL_CONFIG_HOME) {
        return Initialize-DlDirectory -Path $env:DL_CONFIG_HOME
    }
    return Initialize-DlDirectory -Path (Get-DlPlatformRoot -XdgVariable 'XDG_CONFIG_HOME' -XdgDefault '.config')
}

function Get-DlDataRoot {
    <#
    .SYNOPSIS
    The folder holding jobs, sessions and caches, created when missing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:DL_DATA_HOME) {
        return Initialize-DlDirectory -Path $env:DL_DATA_HOME
    }
    return Initialize-DlDirectory -Path (Get-DlPlatformRoot -XdgVariable 'XDG_DATA_HOME' -XdgDefault '.local/share')
}
