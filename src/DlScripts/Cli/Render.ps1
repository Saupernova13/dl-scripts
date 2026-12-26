# What the CLI prints: the result on stdout, either as a short summary or as one JSON document.

$script:DL_JSON_DEPTH = 10
$script:DL_ASCII_LIMIT = 127
$script:DL_STATUS_LABELS = @{ upToDate = 'Up to date'; notFound = 'Not found'; failed = 'Failed'; paused = 'Paused'; removed = 'Removed' }

function Write-DlStdout {
    <#
    .SYNOPSIS
    Writes a line to stdout. The only function that does, so tests can capture it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    [Console]::Out.WriteLine($Text)
}

function Write-DlStderr {
    <#
    .SYNOPSIS
    Writes a line to stderr without a log prefix, for usage text.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    [Console]::Error.WriteLine($Text)
}

function Get-DlResultField {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Result,
        [Parameter(Mandatory)][string]$Name,
        $Default = $null
    )

    $property = $Result.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }
    return $Default
}

function Format-DlListedResult {
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)]$Result)

    $items = @(Get-DlResultField -Result $Result -Name 'items' -Default @())
    if ($items.Count -eq 0) {
        return @([string]$Result.message)
    }
    $lines = @($items | ForEach-Object { if ($_.PSObject.Properties['label']) { [string]$_.label } else { [string]$_ } })
    $tail = @(Get-DlResultField -Result $Result -Name 'logTail' -Default @())
    if ($tail.Count -gt 0) {
        $lines += @('', '--- log ---') + $tail
    }
    return $lines
}

function Format-DlResult {
    <#
    .SYNOPSIS
    Turns a result into the lines of its human summary.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)]$Result)

    $title = $Result.title
    switch ($Result.status) {
        'saved' {
            # With no files to list, the message is the only place the outcome or next step appears.
            $details = @(Get-DlResultField -Result $Result -Name 'paths' -Default @())
            if ($details.Count -eq 0 -and $Result.message) { $details = @($Result.message) }
            return @("Saved: $title") + @($details | ForEach-Object { "  $_" })
        }
        'queued' {
            return @("Queued in qBittorrent: $title", "  Destination: $(Get-DlResultField -Result $Result -Name 'destination' -Default '')")
        }
        'started' {
            $jobId = Get-DlResultField -Result $Result -Name 'jobId' -Default ''
            $destination = Get-DlResultField -Result $Result -Name 'destination' -Default ''
            return @("Started job ${jobId}: $title", "  Destination: $destination", "  Check: dl status $jobId")
        }
        'listed' {
            return (Format-DlListedResult -Result $Result)
        }
        default {
            $lines = @("$($script:DL_STATUS_LABELS[[string]$Result.status]): $title")
            if ($Result.message) {
                $lines += "  $($Result.message)"
            }
            return $lines
        }
    }
}

function ConvertTo-DlJson {
    <#
    .SYNOPSIS
    Serialises a result as one JSON document on one line, ASCII only: every character above 0x7F is a \uXXXX escape.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Result)

    $json = ConvertTo-Json -InputObject $Result -Depth $script:DL_JSON_DEPTH -Compress
    $builder = New-Object System.Text.StringBuilder
    foreach ($character in $json.ToCharArray()) {
        if ([int]$character -gt $script:DL_ASCII_LIMIT) {
            [void]$builder.AppendFormat('\u{0:x4}', [int]$character)
        } else {
            [void]$builder.Append($character)
        }
    }
    return $builder.ToString()
}

function Write-DlResult {
    <#
    .SYNOPSIS
    Prints a result to stdout: the JSON document with -Json, otherwise the summary.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Result,
        [switch]$Json
    )

    if ($Json) {
        Write-DlStdout -Text (ConvertTo-DlJson -Result $Result)
        return
    }
    foreach ($line in (Format-DlResult -Result $Result)) {
        Write-DlStdout -Text $line
    }
}
