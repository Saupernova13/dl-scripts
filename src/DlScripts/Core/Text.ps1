# Pure text helpers: match keys, safe file names, size and time formatting, size parsing.

$script:DL_SAFE_NAME_MAX_LENGTH = 150
# Control characters except tab, CR and LF, which the whitespace collapse turns into spaces.
$script:DL_INVALID_NAME_CHARS = '[<>"/\\|?*\x00-\x08\x0b\x0c\x0e-\x1f]'
$script:DL_BYTE_UNITS = @('B', 'KB', 'MB', 'GB', 'TB')
$script:DL_BYTE_DECIMALS = @(0, 1, 1, 2, 2)
$script:DL_BYTES_PER_UNIT = 1024
$script:DL_SECONDS_PER_MINUTE = 60
$script:DL_SECONDS_PER_HOUR = 3600
$script:DL_SIZE_PATTERN = '^\s*(\d[\d.,]*)\s*([kmgt]?)(?:i?b)?\s*$'
$script:DL_RELEASE_FILLER = @('srt', 'eng', 'english', 'en', 'the', 'and', 'of')

function ConvertTo-DlMatchKey {
    <#
    .SYNOPSIS
    Normalises a title for comparison: decoded, lowercase, runs of non-letters and non-digits as one space.
    .DESCRIPTION
    -DropYear first removes a trailing "(19xx)" or "(20xx)".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [switch]$DropYear
    )

    $key = [System.Net.WebUtility]::HtmlDecode($Text).ToLowerInvariant()
    if ($DropYear) {
        $key = $key -replace '\s*\((19|20)\d{2}\)\s*$', ''
    }
    return ([regex]::Replace($key, '[^\p{L}\p{Nd}]+', ' ')).Trim()
}

function ConvertTo-DlSafeName {
    <#
    .SYNOPSIS
    Makes text safe as one file or folder name on every platform; throws when nothing is left.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $name = $Text.Replace(':', ' - ')
    $name = [regex]::Replace($name, $script:DL_INVALID_NAME_CHARS, '')
    $name = ([regex]::Replace($name, '\s+', ' ')).Trim()
    if ($name.Length -gt $script:DL_SAFE_NAME_MAX_LENGTH) {
        $name = $name.Substring(0, $script:DL_SAFE_NAME_MAX_LENGTH)
    }
    $name = $name.TrimEnd('.', ' ')
    if (-not $name) {
        throw "'$Text' leaves nothing usable as a file name."
    }
    return $name
}

function Format-DlBytes {
    <#
    .SYNOPSIS
    Formats a byte count: 512 B, 12.3 KB, 45.6 MB, 1.23 GB, 2.10 TB (base 1024).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Bytes is the unit being formatted, and the name is fixed by the module design.')]
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][double]$Bytes)

    $value = [Math]::Abs($Bytes)
    $unit = 0
    while ($value -ge $script:DL_BYTES_PER_UNIT -and $unit -lt ($script:DL_BYTE_UNITS.Count - 1)) {
        $value = $value / $script:DL_BYTES_PER_UNIT
        $unit++
    }
    $text = $value.ToString('F' + $script:DL_BYTE_DECIMALS[$unit], [System.Globalization.CultureInfo]::InvariantCulture)
    return '{0}{1} {2}' -f $(if ($Bytes -lt 0) { '-' } else { '' }), $text, $script:DL_BYTE_UNITS[$unit]
}

function Format-DlSpeed {
    <#
    .SYNOPSIS
    Formats a transfer rate in bytes per second, e.g. 4.5 MB/s.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][double]$BytesPerSecond)

    return (Format-DlBytes -Bytes $BytesPerSecond) + '/s'
}

function Format-DlDuration {
    <#
    .SYNOPSIS
    Formats seconds as 42s, 4m 03s or 1h 05m.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][double]$Seconds)

    $total = [int][Math]::Max(0, [Math]::Round($Seconds))
    if ($total -lt $script:DL_SECONDS_PER_MINUTE) {
        return "${total}s"
    }
    if ($total -lt $script:DL_SECONDS_PER_HOUR) {
        return '{0}m {1:D2}s' -f [int][Math]::Floor($total / $script:DL_SECONDS_PER_MINUTE), ($total % $script:DL_SECONDS_PER_MINUTE)
    }
    $minutes = [int][Math]::Floor(($total % $script:DL_SECONDS_PER_HOUR) / $script:DL_SECONDS_PER_MINUTE)
    return '{0}h {1:D2}m' -f [int][Math]::Floor($total / $script:DL_SECONDS_PER_HOUR), $minutes
}

function ConvertFrom-DlSize {
    <#
    .SYNOPSIS
    Parses a size such as '242 MB', '1.5 GiB', '700KB' or '3,5 GB' into bytes (base 1024); throws on garbage.
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    $match = [regex]::Match($Text, $script:DL_SIZE_PATTERN, 'IgnoreCase')
    if (-not $match.Success) {
        throw "'$Text' is not a size such as '242 MB'."
    }
    $number = $match.Groups[1].Value
    if ($number -match '^\d+,\d{1,2}$') {
        $number = $number.Replace(',', '.')
    }
    $value = [double]::Parse($number.Replace(',', ''), [System.Globalization.CultureInfo]::InvariantCulture)
    $prefix = $match.Groups[2].Value.ToLowerInvariant()
    $power = if ($prefix) { 'kmgt'.IndexOf($prefix) + 1 } else { 0 }
    return [long][Math]::Round($value * [Math]::Pow($script:DL_BYTES_PER_UNIT, $power))
}

function Get-DlEditDistance {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Left,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Right
    )

    $previous = 0..$Right.Length
    for ($row = 1; $row -le $Left.Length; $row++) {
        $current = New-Object int[] ($Right.Length + 1)
        $current[0] = $row
        for ($column = 1; $column -le $Right.Length; $column++) {
            $cost = if ($Left[$row - 1] -eq $Right[$column - 1]) { 0 } else { 1 }
            $cheapest = [Math]::Min($current[$column - 1] + 1, $previous[$column] + 1)
            $current[$column] = [Math]::Min($cheapest, $previous[$column - 1] + $cost)
        }
        $previous = $current
    }
    return [int]$previous[$Right.Length]
}

function Get-DlClosestMatch {
    <#
    .SYNOPSIS
    Returns the candidate closest to the text, or $null when none is close enough to be a likely typo.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Candidates
    )

    $limit = [Math]::Max(2, [int][Math]::Floor($Text.Length / 3))
    $best = $null
    $bestDistance = $limit + 1
    foreach ($candidate in $Candidates) {
        $distance = Get-DlEditDistance -Left $Text.ToLowerInvariant() -Right $candidate.ToLowerInvariant()
        if ($distance -lt $bestDistance) {
            $best = $candidate
            $bestDistance = $distance
        }
    }
    return $best
}

function Get-DlReleaseToken {
    <#
    .SYNOPSIS
    Splits a release or file name into lowercase words for matching: years and filler words (srt, eng, the, and, of) left out.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)

    return @(($Name.ToLowerInvariant() -split '[^a-z0-9]+') | Where-Object {
            $_ -and $_ -notmatch '^(19|20)\d\d$' -and $script:DL_RELEASE_FILLER -notcontains $_
        })
}
