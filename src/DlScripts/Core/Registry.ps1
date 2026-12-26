# How commands, workers and config defaults plug in: a tool's file registers itself and no shared
# file changes (ADR 0002). Loaded before every other file because files register as they load.
#
# Mutable state: DL_REGISTRY_CACHE holds the registered commands and config defaults.

$script:DL_REGISTRY_CACHE = @{
    Commands       = @{}
    ConfigDefaults = [ordered]@{}
    Cleaners       = @{}
}

function New-DlUsageError {
    <#
    .SYNOPSIS
    Creates the exception that means "the user typed something wrong": the CLI prints usage and exits 3.
    #>
    [CmdletBinding()]
    [OutputType([System.Exception])]
    param([Parameter(Mandatory)][string]$Message)

    $exception = New-Object System.ArgumentException($Message)
    $exception.Data['DlUsage'] = $true
    return $exception
}

function Test-DlUsageError {
    <#
    .SYNOPSIS
    True when an exception was created by New-DlUsageError.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][System.Exception]$Exception)

    return $Exception.Data.Contains('DlUsage')
}

function Register-DlCommand {
    <#
    .SYNOPSIS
    Registers a command: its name on the command line, the function that runs it and its summary.
    .DESCRIPTION
    -Worker names the function that resumes the command's background jobs (called with -Job and
    returning @{ Status = 'completed'|'failed'; Message = ... }). -Hidden keeps it out of the help.
    -Control names the function dl pause and dl remove call with -Job and -Action 'check', 'pause' or 'remove'.
    'check' runs before the worker is stopped and throws when the job must not be stopped now; 'pause' and
    'remove' run after it is gone ('remove' deletes the job's unfinished pieces, never a finished file).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Function,
        [Parameter(Mandatory)][string]$Summary,
        [string]$Worker = '',
        [string]$Control = '',
        [switch]$Hidden
    )

    $commands = $script:DL_REGISTRY_CACHE.Commands
    if ($commands.ContainsKey($Name)) {
        throw "Command '$Name' is already registered."
    }
    $commands[$Name] = [pscustomobject]@{
        PSTypeName = 'DlScripts.Command'
        Name       = $Name
        Function   = $Function
        Summary    = $Summary
        Worker     = $Worker
        Control    = $Control
        Hidden     = [bool]$Hidden
    }
}

function Get-DlCommand {
    <#
    .SYNOPSIS
    Returns a registered command, or throws a usage error that suggests the closest name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $commands = $script:DL_REGISTRY_CACHE.Commands
    if ($commands.ContainsKey($Name)) {
        return $commands[$Name]
    }
    $message = "Unknown command '$Name'."
    $closest = Get-DlClosestMatch -Text $Name -Candidates @($commands.Keys)
    if ($closest) {
        $message += " Did you mean '$closest'?"
    }
    throw (New-DlUsageError -Message $message)
}

function Get-DlCommandList {
    <#
    .SYNOPSIS
    Returns every registered command, sorted by name, hidden ones included.
    #>
    [CmdletBinding()]
    param()

    return @($script:DL_REGISTRY_CACHE.Commands.Values | Sort-Object -Property Name)
}

function Register-DlConfigDefaults {
    <#
    .SYNOPSIS
    Registers the defaults of one config section. Defaults live in code beside the tool that owns them.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'The name is the module''s public vocabulary: a section''s defaults.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Section,
        [Parameter(Mandatory)][hashtable]$Values
    )

    $defaults = $script:DL_REGISTRY_CACHE.ConfigDefaults
    if ($defaults.Contains($Section)) {
        throw "Config section '$Section' is already registered."
    }
    $keys = [ordered]@{}
    foreach ($key in ($Values.Keys | Sort-Object)) {
        $keys[$key] = $Values[$key]
    }
    $defaults[$Section] = $keys
}

function Get-DlDefaultConfig {
    <#
    .SYNOPSIS
    Returns the registered defaults: section -> key -> value.
    #>
    [CmdletBinding()]
    param()

    return $script:DL_REGISTRY_CACHE.ConfigDefaults
}

function Register-DlCleaner {
    <#
    .SYNOPSIS
    Registers a tool's cleaner for dl clean: the function lists what the tool leaves behind (interrupted downloads, working folders, caches).
    .DESCRIPTION
    The function takes no parameters and returns objects with Path, Kind and Note (a folder or file the tool
    would delete). It must never list anything a running job still uses.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][string]$Function
    )

    $cleaners = $script:DL_REGISTRY_CACHE.Cleaners
    if ($cleaners.ContainsKey($Tool)) {
        throw "Cleaner '$Tool' is already registered."
    }
    $cleaners[$Tool] = $Function
}

function Get-DlCleanerList {
    <#
    .SYNOPSIS
    Returns the registered cleaners as Tool and Function, sorted by tool.
    #>
    [CmdletBinding()]
    param()

    $cleaners = $script:DL_REGISTRY_CACHE.Cleaners
    return @($cleaners.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ Tool = $_; Function = $cleaners[$_] } })
}
