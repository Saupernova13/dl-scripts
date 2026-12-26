# The one result every command returns and its status vocabulary (ADR 0004).

$script:DL_RESULT_EXIT_CODES = @{
    saved    = 0
    queued   = 0
    started  = 0
    listed   = 0
    upToDate = 0
    paused   = 0
    removed  = 0
    notFound = 2
    failed   = 1
}
$script:DL_RESULT_FIELDS = @('tool', 'status', 'title', 'message')

function New-DlResult {
    <#
    .SYNOPSIS
    Creates a command result: tool, status, title and message plus the status's own fields from -Data.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Tool,
        [Parameter(Mandatory)][ValidateSet('saved', 'queued', 'started', 'listed', 'upToDate', 'notFound', 'failed', 'paused', 'removed')][string]$Status,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Title,
        [AllowEmptyString()][string]$Message = '',
        [hashtable]$Data = @{}
    )

    $fields = [ordered]@{
        PSTypeName = 'DlScripts.Result'
        tool       = $Tool
        status     = $Status
        title      = $Title
        message    = $Message
    }
    foreach ($key in $Data.Keys) {
        if ($script:DL_RESULT_FIELDS -contains $key) {
            throw "Result data may not replace the '$key' field."
        }
        $fields[$key] = $Data[$key]
    }
    return [pscustomobject]$fields
}

function Get-DlExitCode {
    <#
    .SYNOPSIS
    Maps a result to the process exit code: 0 done, 1 failed, 2 not found. Usage errors (3) are the CLI's.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)]$Result)

    return [int]$script:DL_RESULT_EXIT_CODES[[string]$Result.status]
}
