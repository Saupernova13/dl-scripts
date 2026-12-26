# dl help: built from the registry's summaries and each command function's comment-based help.

$script:DL_GLOBAL_OPTION_HELP = @(
    @('--json', 'Print the result as one JSON document.'),
    @('--verbose', 'Show debug lines on stderr.'),
    @('--quiet', 'Hide progress and informational lines on stderr.'),
    @('--help', 'Show this help.')
)

function Get-DlGeneralHelp {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $commands = @(Get-DlCommandList | Where-Object { -not $_.Hidden })
    $width = ($commands | ForEach-Object { $_.Name.Length } | Measure-Object -Maximum).Maximum
    $lines = @('Usage: dl <command> [options]', '       dl <link>', '', 'Commands:')
    $lines += $commands | ForEach-Object { '  {0}  {1}' -f $_.Name.PadRight($width), $_.Summary }
    $lines += @('', "Every command also takes --json, --verbose, --quiet and --help.", "Run 'dl help <command>' for a command's options.")
    return ($lines -join [Environment]::NewLine)
}

function Get-DlOptionHelp {
    # The help text of one parameter, or an empty string when the function does not describe it.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Help,
        [Parameter(Mandatory)][string]$ParameterName
    )

    $entry = @($Help.parameters.parameter) | Where-Object { $_.name -eq $ParameterName } | Select-Object -First 1
    if ($entry -and $entry.PSObject.Properties['description'] -and $entry.description) {
        return (($entry.description | ForEach-Object { $_.Text }) -join ' ').Trim()
    }
    return ''
}

function Get-DlHelpDescription {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Help)

    if (-not $Help.PSObject.Properties['description'] -or -not $Help.description) {
        return ''
    }
    return (($Help.description | ForEach-Object { $_.Text }) -join ' ').Trim()
}

function Get-DlOptionLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Specs,
        [Parameter(Mandatory)]$Help
    )

    $options = @()
    foreach ($spec in $Specs) {
        $flag = '--' + $spec.Flags[0]
        if (-not $spec.IsSwitch) {
            $flag += ' <' + $spec.Type.Name.ToLowerInvariant() + '>'
        }
        $text = Get-DlOptionHelp -Help $Help -ParameterName $spec.Name
        # In the description, not the flag: a long list would set the width of the whole flag column.
        if ($spec.ValidValues) {
            $text = ("$text Values: " + ($spec.ValidValues -join '|')).Trim()
        }
        $options += , @($flag, $text)
    }
    $options += $script:DL_GLOBAL_OPTION_HELP
    $width = ($options | ForEach-Object { $_[0].Length } | Measure-Object -Maximum).Maximum
    return @($options | ForEach-Object { ('  {0}  {1}' -f $_[0].PadRight($width), $_[1]).TrimEnd() })
}

function Get-DlUsageLine {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Command,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Specs
    )

    $line = "dl $($Command.Name)"
    foreach ($spec in @($Specs | Where-Object { $_.Position -ge 0 } | Sort-Object -Property Position)) {
        $line += ' <' + (ConvertTo-DlKebabCase -Name $spec.Name) + $(if ($spec.Remaining) { '...' } else { '' }) + '>'
    }
    return "Usage: $line [options]"
}

function Get-DlHelpText {
    <#
    .SYNOPSIS
    Returns the help for one command, or the command list when no name is given.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$CommandName)

    if (-not $CommandName) {
        return (Get-DlGeneralHelp)
    }
    $command = Get-DlCommand -Name $CommandName
    $specs = @(Get-DlParameterSpec -FunctionName $command.Function)
    $help = Get-Help -Name $command.Function -Full
    $synopsis = ([string]$help.Synopsis).Trim()
    $description = if ($synopsis -and $synopsis -notlike "$($command.Function)*") { $synopsis } else { $command.Summary }
    $lines = @((Get-DlUsageLine -Command $command -Specs $specs), '', $description)
    $details = Get-DlHelpDescription -Help $help
    if ($details) {
        $lines += @('', $details)
    }
    $lines += @('', 'Options:') + (Get-DlOptionLine -Specs $specs -Help $help)
    return ($lines -join [Environment]::NewLine)
}
