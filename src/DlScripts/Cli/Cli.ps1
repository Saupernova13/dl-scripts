# The command line: parse, run the registered command, print its result, return the exit code.
# Invoke-DlCli is the only place an exception becomes a failed result (and the only export).

$script:DL_USAGE_EXIT_CODE = 3
$script:DL_HELP_FLAGS = @('--help', '-h', '-?')
# A pasted link as the first word means: dl link <link>.
$script:DL_LINK_PATTERN = '^(https?://|magnet:\?)'

function Resolve-DlRequest {
    # Reads the first word: help, or a command with its parsed arguments. Records the command name
    # in Context as soon as it is known, so a usage error can print that command's usage.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Arguments,
        [Parameter(Mandatory)][hashtable]$Context
    )

    if ($Arguments.Count -eq 0 -or $script:DL_HELP_FLAGS -contains $Arguments[0]) {
        return @{ Help = $true; Name = '' }
    }
    if ($Arguments[0] -eq 'help') {
        $name = if ($Arguments.Count -gt 1) { $Arguments[1] } else { '' }
        if ($name) {
            $Context.Command = (Get-DlCommand -Name $name).Name
        }
        return @{ Help = $true; Name = $name }
    }
    $name = $Arguments[0]
    $words = @($Arguments | Select-Object -Skip 1)
    if ($name -match $script:DL_LINK_PATTERN) {
        $name = 'link'
        $words = @($Arguments)
    }
    $command = Get-DlCommand -Name $name
    $Context.Command = $command.Name
    $parsed = ConvertFrom-DlArgument -CommandName $command.Name -Arguments $words
    $Context.Json = $parsed.Json
    return @{ Help = $parsed.Help; Name = $command.Name; Command = $command; Parsed = $parsed }
}

function Invoke-DlCommandFunction {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request)

    $parsed = $Request.Parsed
    Set-DlLogOption -ShowDebug:$parsed.Verbose -Quiet:$parsed.Quiet
    $splat = $parsed.Parameters
    $output = @(& $Request.Command.Function @splat)
    $result = $output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'DlScripts.Result' } | Select-Object -Last 1
    if (-not $result) {
        throw "Command '$($Request.Name)' returned no result."
    }
    return $result
}

function Write-DlUsageFailure {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][System.Exception]$Exception,
        [Parameter(Mandatory)][AllowEmptyString()][string]$CommandName
    )

    Write-DlLog -Level ERROR -Message $Exception.Message
    Write-DlStderr -Text (Get-DlHelpText -CommandName $CommandName)
    return $script:DL_USAGE_EXIT_CODE
}

function Invoke-DlCli {
    <#
    .SYNOPSIS
    Runs dl with the given arguments and returns the process exit code.
    .DESCRIPTION
    Exit codes: 0 done, 1 failed, 2 not found, 3 bad arguments (usage goes to stderr). The result
    goes to stdout, as a summary or, with --json, one JSON document; logs go to stderr.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([string[]]$Arguments = @())

    $context = @{ Command = ''; Json = $false }
    try {
        $request = Resolve-DlRequest -Arguments @($Arguments) -Context $context
        if ($request.Help) {
            Write-DlStdout -Text (Get-DlHelpText -CommandName $request.Name)
            return 0
        }
        $result = Invoke-DlCommandFunction -Request $request
    } catch {
        if (Test-DlUsageError -Exception $_.Exception) {
            return (Write-DlUsageFailure -Exception $_.Exception -CommandName $context.Command)
        }
        Write-DlLog -Level DEBUG -Message $_.ScriptStackTrace
        $tool = if ($context.Command) { $context.Command } else { 'dl' }
        $result = New-DlResult -Tool $tool -Status failed -Title $tool -Message $_.Exception.Message -Data @{ error = $_.Exception.Message }
    }
    Clear-DlProgress
    Write-DlResult -Result $result -Json:$context.Json
    return (Get-DlExitCode -Result $result)
}
