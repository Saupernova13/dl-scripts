# Shared test helpers: the module under test, a temp data root, fixtures, a fake HTTP server and
# a way to run the CLI while capturing what it prints.

$script:REPO_ROOT = Split-Path -Parent $PSScriptRoot
$script:FAKE_HANDLER_SOURCE = Join-Path $PSScriptRoot 'FakeHttpHandler.cs'

function Import-DlModuleForTest {
    <#
    .SYNOPSIS
    Imports the real module from src, fresh, so tests exercise the code as it runs in production.
    Also discards what the module writes to stderr, so a test run shows only Pester's output; tests
    that assert on stderr capture it themselves with Console.SetError.
    #>
    [CmdletBinding()]
    param()

    [Console]::SetError([System.IO.TextWriter]::Null)
    Import-Module (Join-Path $script:REPO_ROOT 'src/DlScripts/DlScripts.psd1') -Force -Global
}

function New-DlTestRoot {
    <#
    .SYNOPSIS
    Creates a temp folder and points DL_CONFIG_HOME and DL_DATA_HOME into it. Returns the folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('dlt-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $root | Out-Null
    $env:DL_CONFIG_HOME = Join-Path $root 'config'
    $env:DL_DATA_HOME = Join-Path $root 'data'
    return $root
}

function Remove-DlTestRoot {
    <#
    .SYNOPSIS
    Deletes a folder made by New-DlTestRoot and clears the root overrides.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $env:DL_CONFIG_HOME = $null
    $env:DL_DATA_HOME = $null
    Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
}

function Get-DlFixture {
    <#
    .SYNOPSIS
    Reads tests/fixtures/<Area>/<Name>: the lines, or one string with -Raw.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Area,
        [Parameter(Mandatory)][string]$Name,
        [switch]$Raw
    )

    $path = Join-Path (Join-Path (Join-Path $PSScriptRoot 'fixtures') $Area) $Name
    $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    if ($Raw) {
        return $text
    }
    return @($text -split "`r?`n")
}

function Initialize-DlFakeHttp {
    <#
    .SYNOPSIS
    Compiles the fake HTTP handler once per process.
    #>
    [CmdletBinding()]
    param()

    if ('DlTest.FakeHandler' -as [type]) {
        return
    }
    $references = @()
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        $references = @('System.Net.Http')
    }
    $source = [System.IO.File]::ReadAllText($script:FAKE_HANDLER_SOURCE)
    Add-Type -TypeDefinition $source -ReferencedAssemblies $references
}

function New-DlFakeHandler {
    <#
    .SYNOPSIS
    Creates a fake HTTP handler. Queue canned responses, or set -Payload to serve bytes that honour Range.
    #>
    [CmdletBinding()]
    param([byte[]]$Payload)

    Initialize-DlFakeHttp
    $handler = New-Object DlTest.FakeHandler
    if ($Payload) {
        $handler.Payload = $Payload
    }
    return $handler
}

function New-DlFakeResponse {
    <#
    .SYNOPSIS
    Creates one canned response for a fake handler's queue.
    #>
    [CmdletBinding()]
    param(
        [int]$Status = 200,
        [string]$Text = '',
        [byte[]]$Bytes,
        [string]$ContentType = '',
        [string]$Location = '',
        [string]$ContentDisposition = '',
        [double]$RetryAfterSeconds = -1,
        [switch]$Fault,
        [switch]$Hang
    )

    Initialize-DlFakeHttp
    $response = New-Object DlTest.FakeResponse
    $response.Status = $Status
    $body = [System.Text.Encoding]::UTF8.GetBytes($Text)
    if ($Bytes) {
        $body = $Bytes
    }
    $response.Body = [byte[]]$body
    $response.ContentType = $ContentType
    $response.Location = $Location
    $response.ContentDisposition = $ContentDisposition
    $response.RetryAfterSeconds = $RetryAfterSeconds
    $response.Fault = [bool]$Fault
    $response.Hang = [bool]$Hang
    return $response
}

function New-DlTestBytes {
    <#
    .SYNOPSIS
    Creates a deterministic byte array of the given length for download tests.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param([Parameter(Mandatory)][int]$Length)

    $bytes = New-Object byte[] $Length
    for ($index = 0; $index -lt $Length; $index++) {
        $bytes[$index] = [byte](($index * 7 + 3) % 251)
    }
    return , $bytes
}

function Invoke-DlCliCaptured {
    <#
    .SYNOPSIS
    Runs Invoke-DlCli and returns its exit code with everything it wrote to stdout and stderr.
    #>
    [CmdletBinding()]
    param([string[]]$Arguments = @())

    $originalOut = [Console]::Out
    $originalError = [Console]::Error
    $out = New-Object System.IO.StringWriter
    $err = New-Object System.IO.StringWriter
    [Console]::SetOut($out)
    [Console]::SetError($err)
    try {
        $exitCode = Invoke-DlCli -Arguments $Arguments
    } finally {
        [Console]::SetOut($originalOut)
        [Console]::SetError($originalError)
    }
    return [pscustomobject]@{ ExitCode = $exitCode; StdOut = $out.ToString(); StdErr = $err.ToString() }
}

function New-DlTestZip {
    <#
    .SYNOPSIS
    Writes a real zip of the given entries (name to string or byte array), creating the folder when missing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][hashtable]$Entries
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    $zip = [System.IO.Compression.ZipFile]::Open($Path, 'Create')
    try {
        foreach ($name in $Entries.Keys) {
            $bytes = if ($Entries[$name] -is [byte[]]) { $Entries[$name] } else { [System.Text.Encoding]::UTF8.GetBytes([string]$Entries[$name]) }
            $stream = $zip.CreateEntry($name).Open()
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Dispose()
        }
    } finally {
        $zip.Dispose()
    }
}

function Publish-DlModuleFunction {
    <#
    .SYNOPSIS
    Makes module-private functions callable from a test file, still bound to the module (its state, strict mode and mocks).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Name)

    $module = Get-Module -Name DlScripts
    foreach ($command in @(& $module { param($Pattern) Get-Command -Name $Pattern -CommandType Function } $Name)) {
        Set-Item -Path ('function:global:' + $command.Name) -Value $command.ScriptBlock
    }
}

function Set-DlModuleVariable {
    <#
    .SYNOPSIS
    Sets a script-scope variable inside the module (for state a test must reset).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, $Value)

    & (Get-Module -Name DlScripts) { param($VariableName, $VariableValue) Set-Variable -Name $VariableName -Value $VariableValue -Scope Script } $Name $Value
}

function Get-DlModuleVariable {
    <#
    .SYNOPSIS
    Reads a script-scope variable inside the module.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    return (& (Get-Module -Name DlScripts) { param($VariableName) Get-Variable -Name $VariableName -Scope Script -ValueOnly } $Name)
}

Export-ModuleMember -Function Import-DlModuleForTest, New-DlTestRoot, Remove-DlTestRoot, Get-DlFixture,
    New-DlFakeHandler, New-DlFakeResponse, New-DlTestBytes, Invoke-DlCliCaptured, Publish-DlModuleFunction,
    Set-DlModuleVariable, Get-DlModuleVariable, New-DlTestZip
