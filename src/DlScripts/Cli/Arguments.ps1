# Turns command-line words into a splat for a command function, using only the function's own
# signature (ADR 0003): PascalCase parameters become --kebab-case flags.

$script:DL_COMMON_PARAMETERS = [System.Management.Automation.PSCmdlet]::CommonParameters + [System.Management.Automation.PSCmdlet]::OptionalCommonParameters
$script:DL_GLOBAL_FLAGS = @{ json = 'Json'; verbose = 'Verbose'; quiet = 'Quiet'; help = 'Help'; h = 'Help'; '?' = 'Help' }
$script:DL_INTEGER_TYPES = @([int], [long], [int16], [byte])

function ConvertTo-DlKebabCase {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)

    return ([regex]::Replace($Name, '(?<=[a-z0-9])(?=[A-Z])', '-')).ToLowerInvariant()
}

function Get-DlParameterSpec {
    # One spec per command parameter: its flags, type, position and validation.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FunctionName)

    $parameters = (Get-Command -Name $FunctionName -CommandType Function).Parameters
    foreach ($entry in $parameters.Values) {
        if ($script:DL_COMMON_PARAMETERS -contains $entry.Name) {
            continue
        }
        $binding = $entry.Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } | Select-Object -First 1
        $choices = $entry.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } | Select-Object -First 1
        [pscustomobject]@{
            Name        = $entry.Name
            Flags       = @(@($entry.Name) + @($entry.Aliases) | ForEach-Object { ConvertTo-DlKebabCase -Name $_ })
            Type        = $entry.ParameterType
            IsSwitch    = [bool]$entry.SwitchParameter
            IsList      = $entry.ParameterType.IsArray
            Position    = if ($binding -and $binding.Position -ge 0) { $binding.Position } else { -1 }
            Remaining   = [bool]($binding -and $binding.ValueFromRemainingArguments)
            Mandatory   = [bool]($binding -and $binding.Mandatory)
            ValidValues = if ($choices) { @($choices.ValidValues) } else { $null }
        }
    }
}

function Test-DlFlagToken {
    # --name or -x. A lone dash, a number such as -5 and anything else are values.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Token)

    return ($Token -match '^--.' -or $Token -match '^-[A-Za-z?]')
}

function ConvertTo-DlParameterValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Spec,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][string]$FlagText
    )

    if ($Spec.ValidValues) {
        $match = $Spec.ValidValues | Where-Object { $_ -eq $Value } | Select-Object -First 1
        if ($null -eq $match) {
            throw (New-DlUsageError -Message "Invalid value '$Value' for $FlagText. Choose one of: $($Spec.ValidValues -join ', ').")
        }
        return $match
    }
    $type = if ($Spec.IsList) { $Spec.Type.GetElementType() } else { $Spec.Type }
    if ($type -eq [string]) {
        return $Value
    }
    $valid = $true
    if ($script:DL_INTEGER_TYPES -contains $type) { $valid = $Value -match '^-?\d+$' }
    if ($type -eq [bool]) { $valid = $Value -in @('true', 'false') }
    $converted = if ($valid) { $Value -as $type } else { $null }
    if ($null -eq $converted) {
        throw (New-DlUsageError -Message "Invalid value '$Value' for $FlagText (expected $($type.Name)).")
    }
    return $converted
}

function Set-DlParameterValue {
    # Stores a value; list parameters take repeats and comma-separated values.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Spec,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][hashtable]$Parameters,
        [Parameter(Mandatory)][string]$FlagText
    )

    if (-not $Spec.IsList) {
        $Parameters[$Spec.Name] = ConvertTo-DlParameterValue -Spec $Spec -Value $Value -FlagText $FlagText
        return
    }
    $values = @()
    if ($Parameters.ContainsKey($Spec.Name)) {
        $values = @($Parameters[$Spec.Name])
    }
    foreach ($part in ($Value -split ',')) {
        if ($part -ne '') {
            $values += ConvertTo-DlParameterValue -Spec $Spec -Value $part -FlagText $FlagText
        }
    }
    $Parameters[$Spec.Name] = $values -as $Spec.Type
}

function New-DlUnknownFlagError {
    [CmdletBinding()]
    [OutputType([System.Exception])]
    param(
        [Parameter(Mandatory)][string]$Flag,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Specs
    )

    $known = @($Specs | ForEach-Object { $_.Flags }) + @($script:DL_GLOBAL_FLAGS.Keys | Where-Object { $_.Length -gt 1 })
    $closest = Get-DlClosestMatch -Text $Flag -Candidates @($known)
    $message = "Unknown option '--$Flag'."
    if ($closest) {
        $message += " Did you mean '--$closest'?"
    }
    return (New-DlUsageError -Message $message)
}

function Split-DlFlagToken {
    # '--dest=D:\x' -> Name '--dest', Value 'D:\x', Flag 'dest'. Value is $null when there is no '='.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Token)

    $name = $Token
    $value = $null
    if ($Token -match '^(--[^=]+)=(.*)$') {
        $name = $Matches[1]
        $value = $Matches[2]
    }
    return [pscustomobject]@{ Name = $name; Value = $value; Flag = $name.TrimStart('-').ToLowerInvariant() }
}

function Read-DlValueFlag {
    # A flag that takes a value, inline (--x=v) or as the next token. Returns the next unread index.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]$Spec,
        [Parameter(Mandatory)]$Flag,
        [Parameter(Mandatory)][string[]]$Tokens,
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)][hashtable]$Parameters
    )

    if ($null -ne $Flag.Value) {
        Set-DlParameterValue -Spec $Spec -Value $Flag.Value -Parameters $Parameters -FlagText $Flag.Name
        return ($Index + 1)
    }
    if ($Index + 1 -ge $Tokens.Count -or $Tokens[$Index + 1] -match '^--.') {
        throw (New-DlUsageError -Message "Option '$($Flag.Name)' needs a value.")
    }
    Set-DlParameterValue -Spec $Spec -Value $Tokens[$Index + 1] -Parameters $Parameters -FlagText $Flag.Name
    return ($Index + 2)
}

function Read-DlFlag {
    # Handles the flag at Tokens[Index] and returns the index of the next unread token.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Specs,
        [Parameter(Mandatory)][string[]]$Tokens,
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)][hashtable]$Result
    )

    $flag = Split-DlFlagToken -Token $Tokens[$Index]
    $spec = @($Specs | Where-Object { $_.Flags -contains $flag.Flag }) | Select-Object -First 1
    $isGlobal = $script:DL_GLOBAL_FLAGS.ContainsKey($flag.Flag) -and -not $spec
    if (-not $spec -and -not $isGlobal) {
        throw (New-DlUnknownFlagError -Flag $flag.Flag -Specs $Specs)
    }
    if ($isGlobal -or $spec.IsSwitch) {
        if ($null -ne $flag.Value) {
            throw (New-DlUsageError -Message "Option '$($flag.Name)' does not take a value.")
        }
        if ($isGlobal) { $Result[$script:DL_GLOBAL_FLAGS[$flag.Flag]] = $true } else { $Result.Parameters[$spec.Name] = $true }
        return ($Index + 1)
    }
    return (Read-DlValueFlag -Spec $spec -Flag $flag -Tokens $Tokens -Index $Index -Parameters $Result.Parameters)
}

function Read-DlToken {
    # Reads every flag into Result and returns the remaining words, which are positional values.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Specs,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Tokens,
        [Parameter(Mandatory)][hashtable]$Result
    )

    $words = @()
    $flagsAllowed = $true
    $index = 0
    while ($index -lt $Tokens.Count) {
        if ($flagsAllowed -and $Tokens[$index] -eq '--') {
            $flagsAllowed = $false
            $index++
        } elseif ($flagsAllowed -and (Test-DlFlagToken -Token $Tokens[$index])) {
            $index = Read-DlFlag -Specs $Specs -Tokens $Tokens -Index $index -Result $Result
        } else {
            $words += $Tokens[$index]
            $index++
        }
    }
    return , $words
}

function Set-DlPositionalValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Specs,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Words,
        [Parameter(Mandatory)][hashtable]$Result
    )

    $next = 0
    foreach ($spec in @($Specs | Where-Object { $_.Position -ge 0 } | Sort-Object -Property Position)) {
        if ($next -ge $Words.Count) {
            break
        }
        $text = $Words[$next]
        if ($spec.Remaining) {
            $text = $Words[$next..($Words.Count - 1)] -join ' '
            $next = $Words.Count - 1
        }
        Set-DlParameterValue -Spec $spec -Value $text -Parameters $Result.Parameters -FlagText ('<' + (ConvertTo-DlKebabCase -Name $spec.Name) + '>')
        $next++
    }
    if ($next -lt $Words.Count) {
        throw (New-DlUsageError -Message "Unexpected argument '$($Words[$next])'.")
    }
}

function Assert-DlMandatoryParameter {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Specs,
        [Parameter(Mandatory)][hashtable]$Parameters
    )

    foreach ($spec in $Specs) {
        if ($spec.Mandatory -and -not $Parameters.ContainsKey($spec.Name)) {
            $shown = if ($spec.Position -ge 0) { '<' + $spec.Flags[0] + '>' } else { '--' + $spec.Flags[0] }
            throw (New-DlUsageError -Message "Missing required argument $shown.")
        }
    }
}

function ConvertFrom-DlArgument {
    <#
    .SYNOPSIS
    Parses a command's arguments into a splat for its function, plus the global flags.
    .DESCRIPTION
    Returns @{ Parameters; Json; Verbose; Quiet; Help }. Flags come from the function's signature:
    --kebab-case for each parameter and [Alias()] name, a bare flag for a [switch], --x value or
    --x=value otherwise, [string[]] takes repeats or commas, Position parameters take the
    remaining words in order, and a ValueFromRemainingArguments string joins what is left. Bad
    input throws a usage error.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CommandName,
        [AllowEmptyCollection()][string[]]$Arguments = @()
    )

    $command = Get-DlCommand -Name $CommandName
    $specs = @(Get-DlParameterSpec -FunctionName $command.Function)
    $result = @{ Parameters = @{}; Json = $false; Verbose = $false; Quiet = $false; Help = $false }
    $words = Read-DlToken -Specs $specs -Tokens @($Arguments) -Result $result
    Set-DlPositionalValue -Specs $specs -Words $words -Result $result
    if (-not $result.Help) {
        Assert-DlMandatoryParameter -Specs $specs -Parameters $result.Parameters
    }
    return $result
}
