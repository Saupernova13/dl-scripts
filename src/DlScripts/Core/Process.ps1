# Native tools and processes: finding ffmpeg or 7-Zip, running them, and starting detached workers.

$script:DL_NATIVE_TOOLS = @{
    '7z'     = @{
        Folder = '7-Zip'
        Hint   = 'Install 7-Zip (winget install 7zip.7zip, or apt install p7zip-full) and make sure 7z is on PATH.'
    }
    'ffmpeg' = @{
        Folder = 'ffmpeg\bin'
        Hint   = 'Install ffmpeg (winget install Gyan.FFmpeg, or apt install ffmpeg) and make sure ffmpeg is on PATH.'
    }
    'ffprobe' = @{
        Folder = 'ffmpeg\bin'
        Hint   = 'Install ffmpeg (winget install Gyan.FFmpeg, or apt install ffmpeg), which brings ffprobe, and make sure ffprobe is on PATH.'
    }
}
$script:DL_PROGRAM_FILES_VARIABLES = @('ProgramFiles', 'ProgramFiles(x86)')
$script:DL_PROCESS_STOP_POLLS = 50
$script:DL_PROCESS_STOP_POLL_SEC = 0.2

function Get-DlKnownToolDirectory {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    if (-not (Test-DlWindows) -or -not $script:DL_NATIVE_TOOLS.ContainsKey($Name)) {
        return
    }
    foreach ($variable in $script:DL_PROGRAM_FILES_VARIABLES) {
        $base = [Environment]::GetEnvironmentVariable($variable)
        if ($base) {
            Join-Path $base $script:DL_NATIVE_TOOLS[$Name].Folder
        }
    }
}

function Find-DlNativeTool {
    <#
    .SYNOPSIS
    Returns the full path of a native tool: on PATH first, then in its usual install folder; throws with an install hint.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)

    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) {
        return $command.Source
    }
    $fileName = if (Test-DlWindows) { "$Name.exe" } else { $Name }
    foreach ($directory in @(Get-DlKnownToolDirectory -Name $Name)) {
        $candidate = Join-Path $directory $fileName
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }
    $hint = if ($script:DL_NATIVE_TOOLS.ContainsKey($Name)) { $script:DL_NATIVE_TOOLS[$Name].Hint } else { "Install '$Name' and make sure it is on PATH." }
    throw "'$Name' was not found. $hint"
}

function ConvertTo-DlQuotedArgument {
    # Quotes one argument by the rules every .NET and C runtime command-line parser follows.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)

    if ($Value -ne '' -and $Value -notmatch '[\s"]') {
        return $Value
    }
    $escaped = [regex]::Replace($Value, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return '"' + $escaped + '"'
}

function Invoke-DlNativeTool {
    <#
    .SYNOPSIS
    Runs a native program and returns ExitCode, StdOut and StdErr, both decoded as UTF-8.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$ArgumentList = @()
    )

    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $Path
    $info.Arguments = (@($ArgumentList | ForEach-Object { ConvertTo-DlQuotedArgument -Value $_ })) -join ' '
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $info.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $process = [System.Diagnostics.Process]::Start($info)
    try {
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut   = $stdout.GetAwaiter().GetResult()
            StdErr   = $stderr.GetAwaiter().GetResult()
        }
    } finally {
        $process.Dispose()
    }
}

function Get-DlPowerShellPath {
    <#
    .SYNOPSIS
    The executable of the PowerShell host that is running, so a worker runs on the same edition.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $path = (Get-Process -Id $PID).Path
    if ($path) {
        return $path
    }
    return $(if (Test-DlWindows) { 'powershell.exe' } else { 'pwsh' })
}

function Start-DlCimProcess {
    # Win32_Process.Create starts a process that inherits none of our handles, so a caller reading
    # our output through a pipe is not held open until the worker exits. Returns 0 when CIM refuses.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleCommands', '', Justification = 'Windows only: the caller checks Test-DlWindows, and a refusal falls back to ProcessStartInfo.')]
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][string]$CommandLine)

    try {
        $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }
        $created = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -ErrorAction Stop -Arguments @{
            CommandLine               = $CommandLine
            ProcessStartupInformation = $startup
        }
        if ($created.ReturnValue -eq 0 -and $created.ProcessId) {
            return [int]$created.ProcessId
        }
        Write-DlLog -Level DEBUG -Message "Win32_Process.Create returned $($created.ReturnValue); falling back to ProcessStartInfo."
    } catch {
        Write-DlLog -Level DEBUG -Message "Win32_Process.Create failed ($($_.Exception.Message)); falling back to ProcessStartInfo."
    }
    return 0
}

function Start-DlDetachedWindows {
    # The worker must not inherit this console's handles or the caller's terminal hangs on it. The
    # pid returned is cmd.exe's; a worker that needs its own pid records $PID.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @()
    )

    $quoted = (@($FilePath) + @($ArgumentList) | ForEach-Object { '"{0}"' -f $_ }) -join ' '
    $arguments = '/c "{0} > NUL 2>&1"' -f $quoted
    $processId = Start-DlCimProcess -CommandLine "cmd.exe $arguments"
    if ($processId) {
        return $processId
    }
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = 'cmd.exe'
    $info.Arguments = $arguments
    $info.CreateNoWindow = $true
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::Start($info)
    $process.StandardInput.Close()
    $process.StandardOutput.Close()
    $process.StandardError.Close()
    return $process.Id
}

function ConvertTo-DlShellQuote {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)

    return "'" + ($Value -replace "'", "'\''") + "'"
}

function Start-DlDetachedLinux {
    # systemd-run --user puts the worker under the user manager, which survives the end of an ssh
    # session (SteamOS kills a session's whole cgroup); setsid is the fallback where it is missing.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [Parameter(Mandatory)][string]$UnitName
    )

    $worker = (@($FilePath) + @($ArgumentList) | ForEach-Object { ConvertTo-DlShellQuote -Value $_ }) -join ' '
    $silent = '--property=StandardOutput=null --property=StandardError=null --property=StandardInput=null'
    $script = @(
        'has_user_bus() { command -v systemd-run >/dev/null 2>&1 && [ -S "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus" ]; }'
        "if has_user_bus && systemd-run --user --collect --quiet --unit=$UnitName $silent $worker >/dev/null 2>&1; then"
        "    systemctl --user show -p MainPID --value $UnitName.service 2>/dev/null"
        '    exit 0'
        'fi'
        "setsid $worker > /dev/null 2>&1 < /dev/null & echo `$!"
    ) -join "`n"
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = '/bin/sh'
    $info.ArgumentList.Add('-c')
    $info.ArgumentList.Add($script)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $process = [System.Diagnostics.Process]::Start($info)
    $workerPid = $process.StandardOutput.ReadLine() -as [int]
    $process.WaitForExit()
    if ($workerPid) {
        return $workerPid
    }
    return $process.Id
}

function Start-DlDetachedProcess {
    <#
    .SYNOPSIS
    Starts a program detached from this console and session, with its output discarded, and returns its pid.
    .DESCRIPTION
    On Windows the pid is cmd.exe's, not the program's. On Linux the unit is named dl-<Name>.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_.-]+$')][string]$Name
    )

    if (Test-DlWindows) {
        return (Start-DlDetachedWindows -FilePath $FilePath -ArgumentList $ArgumentList)
    }
    return (Start-DlDetachedLinux -FilePath $FilePath -ArgumentList $ArgumentList -UnitName "dl-$Name")
}

function Get-DlProcessCommandLine {
    # The command line of a process, or '' when it cannot be read (gone, or not ours to read).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleCommands', '', Justification = 'Windows only: the Linux branch reads /proc.')]
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][int]$ProcessId)

    try {
        if (Test-DlWindows) {
            $process = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction Stop
            return [string]$process.CommandLine
        }
        # The arguments are NUL separated.
        $bytes = [System.IO.File]::ReadAllBytes("/proc/$ProcessId/cmdline")
        return [System.Text.Encoding]::UTF8.GetString($bytes).Replace([string][char]0, ' ').Trim()
    } catch {
        Write-DlLog -Level DEBUG -Message "Command line of process $ProcessId is not readable: $($_.Exception.Message)"
        return ''
    }
}

function Test-DlProcessAlive {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][int]$ProcessId)

    return [bool](Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)
}

function Stop-DlProcessTree {
    <#
    .SYNOPSIS
    Stops a process and its children (7-Zip, ffmpeg...) and waits until it is gone; a process already gone is success.
    .DESCRIPTION
    Nothing is stopped unless the process's command line contains -CommandText: a worker can run in someone's
    terminal and pids get reused, so a shell or a stranger must never be killed. Never stops this process.
    Throws when the command line does not match or the process is still there after about 10 seconds.
    .PARAMETER ProcessId
    The process to stop.
    .PARAMETER CommandText
    Text its command line must contain (the job id for a worker).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$ProcessId,
        [Parameter(Mandatory)][string]$CommandText
    )

    if ($ProcessId -eq $PID) {
        throw "Process $ProcessId is this process: not stopping it."
    }
    if (-not (Test-DlProcessAlive -ProcessId $ProcessId)) {
        return
    }
    $commandLine = Get-DlProcessCommandLine -ProcessId $ProcessId
    if (-not $commandLine.Contains($CommandText)) {
        # It may have exited between the two reads: then there is nothing left to stop.
        if (-not (Test-DlProcessAlive -ProcessId $ProcessId)) { return }
        throw "Process $ProcessId is not the worker of '$CommandText' (its command line does not contain it): not stopping it."
    }
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        try {
            (Get-Process -Id $ProcessId).Kill($true)
        } catch {
            if (Test-DlProcessAlive -ProcessId $ProcessId) { throw }
        }
    } else {
        [void](Invoke-DlNativeTool -Path 'taskkill.exe' -ArgumentList @('/PID', "$ProcessId", '/T', '/F'))
    }
    for ($wait = 0; Test-DlProcessAlive -ProcessId $ProcessId; $wait++) {
        if ($wait -ge $script:DL_PROCESS_STOP_POLLS) {
            throw "Process $ProcessId is still running after $($script:DL_PROCESS_STOP_POLLS * $script:DL_PROCESS_STOP_POLL_SEC) seconds."
        }
        Wait-DlDelay -Seconds $script:DL_PROCESS_STOP_POLL_SEC
    }
}
