# Logging and progress. Everything here goes to stderr (stdout carries the result, ADR 0004) and,
# when a file sink is set, to that file as well.
#
# Mutable state: DL_LOG_CACHE holds the options set by Set-DlLogOption and the progress line state.

$script:DL_LOG_CACHE = @{
    ShowDebug        = $false
    Quiet            = $false
    FilePath         = ''
    ProgressWidth    = 0
    LastFileProgress = [datetime]::MinValue
}
$script:DL_FILE_PROGRESS_INTERVAL_SEC = 30
$script:DL_ANSI_ESCAPE = [string][char]27
$script:DL_LOG_STYLES = @{
    DEBUG   = @{ Color = 'DarkGray'; Ansi = '90' }
    INFO    = @{ Color = 'Cyan'; Ansi = '36' }
    SUCCESS = @{ Color = 'Green'; Ansi = '32' }
    WARN    = @{ Color = 'Yellow'; Ansi = '33' }
    ERROR   = @{ Color = 'Red'; Ansi = '31' }
}

function Set-DlLogOption {
    <#
    .SYNOPSIS
    Sets what Write-DlLog shows and where it also writes.
    .DESCRIPTION
    Only the options you pass change. -ShowDebug shows DEBUG lines on stderr, -Quiet hides INFO and
    SUCCESS lines and progress, -FilePath adds a file sink that receives every line, whatever its
    level (an empty path removes the sink).
    #>
    [CmdletBinding()]
    param(
        [switch]$ShowDebug,
        [switch]$Quiet,
        [string]$FilePath
    )

    $cache = $script:DL_LOG_CACHE
    if ($PSBoundParameters.ContainsKey('ShowDebug')) { $cache.ShowDebug = [bool]$ShowDebug }
    if ($PSBoundParameters.ContainsKey('Quiet')) { $cache.Quiet = [bool]$Quiet }
    if ($PSBoundParameters.ContainsKey('FilePath')) {
        if ($FilePath) {
            Initialize-DlDirectory -Path (Split-Path -Parent $FilePath) | Out-Null
        }
        $cache.FilePath = $FilePath
        $cache.LastFileProgress = [datetime]::MinValue
    }
}

function Test-DlStderrInteractive {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return (-not [Console]::IsErrorRedirected)
}

function Test-DlLogVisible {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Level)

    if ($Level -eq 'DEBUG') { return $script:DL_LOG_CACHE.ShowDebug }
    if ($Level -eq 'INFO' -or $Level -eq 'SUCCESS') { return (-not $script:DL_LOG_CACHE.Quiet) }
    return $true
}

function Write-DlStderrLine {
    # Colour only on an interactive stderr. Windows colours through the console, Linux with ANSI
    # codes in the text: Console.ForegroundColor on Linux writes its escapes to stdout.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Level,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )

    $style = $script:DL_LOG_STYLES[$Level]
    if (-not (Test-DlStderrInteractive)) {
        [Console]::Error.WriteLine($Text)
    } elseif (Test-DlWindows) {
        $previous = [Console]::ForegroundColor
        [Console]::ForegroundColor = [ConsoleColor]$style.Color
        try {
            [Console]::Error.WriteLine($Text)
        } finally {
            [Console]::ForegroundColor = $previous
        }
    } else {
        $esc = $script:DL_ANSI_ESCAPE
        [Console]::Error.WriteLine("$esc[$($style.Ansi)m$Text$esc[0m")
    }
}

function Add-DlLogFileLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Level,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message
    )

    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = '{0} [{1}] {2}{3}' -f $stamp, $Level, $Message, [Environment]::NewLine
    Write-DlTextFile -Path $script:DL_LOG_CACHE.FilePath -Content $line -Append
}

function Clear-DlProgress {
    <#
    .SYNOPSIS
    Erases the progress line from an interactive stderr so the next line starts clean.
    #>
    [CmdletBinding()]
    param()

    $cache = $script:DL_LOG_CACHE
    if ($cache.ProgressWidth -gt 0) {
        [Console]::Error.Write("`r" + (' ' * $cache.ProgressWidth) + "`r")
        $cache.ProgressWidth = 0
    }
}

function Write-DlLog {
    <#
    .SYNOPSIS
    Writes one log line to stderr and to the file sink.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR', 'SUCCESS')][string]$Level = 'INFO',
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message
    )

    if ($script:DL_LOG_CACHE.FilePath) {
        Add-DlLogFileLine -Level $Level -Message $Message
    }
    if (Test-DlLogVisible -Level $Level) {
        Clear-DlProgress
        Write-DlStderrLine -Level $Level -Text "[$Level] $Message"
    }
}

function Write-DlFileProgress {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Line)

    $cache = $script:DL_LOG_CACHE
    $now = Get-DlUtcNow
    if (($now - $cache.LastFileProgress).TotalSeconds -ge $script:DL_FILE_PROGRESS_INTERVAL_SEC) {
        $cache.LastFileProgress = $now
        Add-DlLogFileLine -Level 'INFO' -Message $Line
    }
}

function Write-DlProgress {
    <#
    .SYNOPSIS
    Shows progress: an updating line on an interactive stderr, a throttled line in the file sink.
    .DESCRIPTION
    With a file sink the line goes to the file at most every 30 seconds. Without one it overwrites
    itself on an interactive stderr, and prints nothing when stderr is redirected or -Quiet is set.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Text,
        [double]$Fraction = -1
    )

    $line = $Text
    if ($Fraction -ge 0) {
        $line = '{0} {1}%' -f $Text, [int][Math]::Floor($Fraction * 100)
    }
    $cache = $script:DL_LOG_CACHE
    if ($cache.FilePath) {
        Write-DlFileProgress -Line $line
    } elseif (-not $cache.Quiet -and (Test-DlStderrInteractive)) {
        $cache.ProgressWidth = [Math]::Max($cache.ProgressWidth, $line.Length)
        [Console]::Error.Write("`r" + $line.PadRight($cache.ProgressWidth))
    }
}
