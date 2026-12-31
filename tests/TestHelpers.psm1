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
    The network is fake: a request nothing answers throws, and no test reaches a server (this PC's
    qBittorrent included) by forgetting Use-DlFakeHttp. Likewise a test that reaches a detached process
    or a Telegram socket without mocking it gets a throw.
    .PARAMETER RealNetwork
    For *.Live.Tests.ps1 only: the network, processes and Telegram are all real.
    .PARAMETER RealProcess
    For the tests of Start-DlDetachedProcess itself.
    #>
    [CmdletBinding()]
    param([switch]$RealNetwork, [switch]$RealProcess)

    [Console]::SetError([System.IO.TextWriter]::Null)
    Import-Module (Join-Path $script:REPO_ROOT 'src/DlScripts/DlScripts.psd1') -Force -Global
    if ($RealNetwork) {
        return
    }
    if (-not $RealProcess) {
        & (Get-Module -Name DlScripts) {
            function script:Start-DlDetachedProcess {
                [CmdletBinding()]
                [OutputType([int])]
                param(
                    [Parameter(Mandatory)][string]$FilePath,
                    [string[]]$ArgumentList = @(),
                    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_.-]+$')][string]$Name
                )
                throw 'test started a real background process: mock Start-DlDetachedProcess'
            }
        }
    }
    & (Get-Module -Name DlScripts) {
        function script:Get-TgConnection {
            param([int]$Dc, [switch]$Authorize, [switch]$ForceNewKey)
            throw 'test opened a real Telegram connection: mock Get-TgConnection'
        }
    }
    Initialize-DlFakeHttp
    # Also the sessions the code makes for itself (New-DlHttpSession without -Handler).
    & (Get-Module -Name DlScripts) {
        function script:New-DlHttpClientHandler {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)][System.Net.CookieContainer]$CookieContainer,
                [Parameter(Mandatory)][bool]$AllowRedirect
            )
            New-Object DlTest.FakeHandler
        }
    }
    $null = Use-DlFakeHttp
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

function Use-DlFakeHttp {
    <#
    .SYNOPSIS
    Puts a fake handler behind both of the module's shared HTTP sessions and returns it. Undo with Reset-DlFakeHttp.
    #>
    [CmdletBinding()]
    param()

    $handler = New-DlFakeHandler
    & (Get-Module -Name DlScripts) {
        param($Fake)
        $script:DL_HTTP_CACHE['Default'] = New-DlHttpSession -Handler $Fake
        $script:DL_HTTP_CACHE['NoRedirect'] = New-DlHttpSession -Handler $Fake -NoRedirect
    } $handler
    return $handler
}

function Reset-DlFakeHttp {
    <#
    .SYNOPSIS
    Puts a fresh, empty fake behind both shared sessions, so nothing a test set up answers the next one.
    #>
    [CmdletBinding()]
    param()

    $null = Use-DlFakeHttp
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
        $Json,
        [byte[]]$Bytes,
        [string]$ContentType = '',
        [string]$Location = '',
        [string]$ContentDisposition = '',
        [double]$RetryAfterSeconds = -1,
        [hashtable]$Headers = @{},
        [switch]$Fault,
        [switch]$Hang,
        [switch]$TimeOut
    )

    Initialize-DlFakeHttp
    $response = New-Object DlTest.FakeResponse
    $response.Status = $Status
    if ($PSBoundParameters.ContainsKey('Json')) {
        $Text = ConvertTo-Json -InputObject $Json -Depth 10 -Compress
        if (-not $ContentType) { $ContentType = 'application/json' }
    }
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
    $response.TimeOut = [bool]$TimeOut
    foreach ($name in $Headers.Keys) { $response.Headers[$name] = [string]$Headers[$name] }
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

function Get-DlFakeTgAnswer {
    <#
    .SYNOPSIS
    What the Telegram server answers one call, for a mock of Invoke-TgRpc: the bot replies with -Reply, or with -File as a .torrent.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Query, [string]$Reply = '', [byte[]]$File)

    switch ($Query._) {
        'contacts.resolveUsername' {
            return @{ peer = @{ _ = 'peerUser'; user_id = [long]5 }; users = @(@{ id = [long]5; access_hash = [long]6 }); chats = @() }
        }
        'messages.sendMessage' { return @{ _ = 'updateShortSentMessage'; id = 10 } }
        'upload.getFile' { return @{ _ = 'upload.file'; bytes = $File } }
        'messages.getHistory' {
            # A limit of 1 is the look for the newest message before a send: the chat is empty then.
            if ($Query.limit -eq 1) { return @{ _ = 'messages.messages'; messages = @() } }
            $media = $null
            if ($File) {
                $media = @{ _ = 'messageMediaDocument'; document = @{
                        _ = 'document'; id = [long]1; access_hash = [long]2; file_reference = [byte[]](1); dc_id = 0; size = [long]$File.Length
                        mime_type = 'application/x-bittorrent'; attributes = @(@{ _ = 'documentAttributeFilename'; file_name = 'game.torrent' })
                    }
                }
            }
            $message = @{ _ = 'message'; id = 11; date = 0; out = $false; message = $Reply; entities = @(); media = $media; reply_markup = $null }
            return @{ _ = 'messages.messages'; messages = @($message) }
        }
    }
    throw "The fake Telegram server does not know $($Query._)."
}

function Register-DlPs5ToolsStub {
    <#
    .SYNOPSIS
    Defines the PS5Tools commands the module calls, so tests can mock them. That module is not loaded in tests.
    #>
    [CmdletBinding()]
    param()

    Set-Item -Path function:global:Get-PS5Config -Value { [CmdletBinding()] param() throw 'Get-PS5Config was not mocked' }
    Set-Item -Path function:global:Install-PS5Pkg -Value { [CmdletBinding()] param([string[]]$Remote, $Name, [switch]$Force, $ComputerName) throw 'Install-PS5Pkg was not mocked' }
    Set-Item -Path function:global:Move-PS5Item -Value { [CmdletBinding()] param($Remote, $To, $ComputerName) throw 'Move-PS5Item was not mocked' }
    Set-Item -Path function:global:Expand-PS5Nsz -Value { [CmdletBinding()] param($Remote, $To, [switch]$Force, $ComputerName) throw 'Expand-PS5Nsz was not mocked' }
    Set-Item -Path function:global:Get-PS5Item -Value { [CmdletBinding()] param($Remote, $ComputerName) throw 'Get-PS5Item was not mocked' }
    Set-Item -Path function:global:New-PS5Directory -Value { [CmdletBinding()] param($Remote, $ComputerName) throw 'New-PS5Directory was not mocked' }
}

function Unregister-DlPs5ToolsStub {
    <#
    .SYNOPSIS
    Removes the stubs of Register-DlPs5ToolsStub.
    #>
    [CmdletBinding()]
    param()

    Remove-Item -Path function:Get-PS5Config, function:Install-PS5Pkg, function:Move-PS5Item, function:Expand-PS5Nsz,
        function:Get-PS5Item, function:New-PS5Directory -ErrorAction SilentlyContinue
}

function Get-DlTestMockViolation {
    <#
    .SYNOPSIS
    One object for each Mock in the test files of a function this module defines and EdgeFunctions.psd1 does not list.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Path)

    $edges = (Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'EdgeFunctions.psd1')).Functions
    $own = @(Get-ChildItem -LiteralPath (Join-Path $script:REPO_ROOT 'src') -Filter '*.ps1' -Recurse -File |
            Select-String -Pattern '^function\s+([\w-]+)' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    foreach ($file in (Resolve-Path -Path $Path)) {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.ProviderPath, [ref]$null, [ref]$null)
        $mocks = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Mock' }, $true)
        foreach ($mock in $mocks) {
            $command = ''
            $elements = @($mock.CommandElements)
            for ($index = 1; $index -lt $elements.Count; $index++) {
                $element = $elements[$index]
                if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                    if ('CommandName'.StartsWith($element.ParameterName, 'OrdinalIgnoreCase')) { $command = $elements[$index + 1].SafeGetValue(); break }
                    # -ModuleName and -ParameterFilter take a value; -Verifiable does not.
                    if (-not $element.Argument -and 'Verifiable' -notlike "$($element.ParameterName)*") { $index++ }
                    continue
                }
                if ($element -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $command = $element.Value; break }
            }
            if ($own -contains $command -and $edges -notcontains $command) {
                [pscustomobject]@{ File = $file.ProviderPath; Line = $mock.Extent.StartLineNumber; Command = $command }
            }
        }
    }
}

function Set-DlTestConfig {
    <#
    .SYNOPSIS
    Writes config.json into the test root (New-DlTestRoot first) and drops the config cache.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Value)

    New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), (ConvertTo-Json -InputObject $Value -Depth 10))
    & (Get-Module -Name DlScripts) { Clear-DlConfigCache }
}

function Add-DlFakeQBittorrent {
    <#
    .SYNOPSIS
    Gives a fake handler (Use-DlFakeHttp) the qBittorrent Web API at http://qbit: the torrent list, each torrent's
    files, and add, stop, start, delete and file priority, which succeed. Point qbittorrent.url at it with Set-DlTestConfig.
    Calling it again on the same handler queues the next answer of the list and the files: each request takes
    one, and the last one stays.
    .PARAMETER Torrent
    The torrents torrents/info lists, whatever it is asked for.
    .PARAMETER File
    The torrents' files, keyed by hash.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Handler,
        [object[]]$Torrent = @(),
        [hashtable]$File = @{}
    )

    $api = 'http://qbit/api/v2/torrents'
    $Handler.AddRoute('^GET http://qbit/api/v2/app/version', (New-DlFakeResponse -Text 'v5.0.0'))
    $Handler.AddRoute("^GET $api/info", (New-DlFakeResponse -Json @($Torrent)))
    foreach ($hash in $File.Keys) {
        $Handler.AddRoute("^GET $api/files\?hash=$hash", (New-DlFakeResponse -Json @($File[$hash])))
    }
    $Handler.AddRoute("^POST $api/add", (New-DlFakeResponse -Text 'Ok.'))
    $Handler.AddRoute("^POST $api/(stop|start|delete|filePrio)", (New-DlFakeResponse))
}

function Get-DlFakeQBittorrentChange {
    <#
    .SYNOPSIS
    The POSTs a fake qBittorrent received, as "<action> <body>" (such as "stop hashes=<hash>").
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Handler)

    return @($Handler.GetRequests() | Where-Object { $_.Method -eq 'POST' } | ForEach-Object { "$(([string]$_.Uri -split '/')[-1]) $($_.Body)" })
}

function New-DlGetComicsSearch {
    <#
    .SYNOPSIS
    A getcomics.org search page as the captures in fixtures/getcomics have it, linking page -NextPage when given.
    .PARAMETER Row
    "Title|url" per result, newest first.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string[]]$Row = @(), [int]$NextPage)

    $html = foreach ($entry in $Row) {
        $title, $url = $entry -split '\|'
        "<h1 class=`"post-title`"><a href=`"$url`">$title</a></h1>"
    }
    $next = if ($NextPage) { "<a href=`"https://getcomics.org/page/$NextPage/?s=x`">Next</a>" } else { '' }
    return "<html>$($html -join '')$next</html>"
}

function New-DlGetComicsPost {
    <#
    .SYNOPSIS
    A getcomics.org volume-list post: -Files volumes of 100 MB, each with a PIXELDRAIN link to dls/<Key><n>. No files: external hosts only.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Title, [string]$Key = 'x', [int]$Files = 1, [string]$Size = '300 MB')

    $items = for ($i = 1; $i -le $Files; $i++) { "<li>$Title part $i (100 MB) :<br /><a href=`"https://getcomics.org/dls/$Key$i`"><span>PIXELDRAIN</span></a></li>" }
    return "<h1 class=`"post-title`">$Title</h1><p><strong>Size :</strong> $Size</p><ul>$($items -join '')</ul>"
}

function New-DlTestSpeechLevel {
    <#
    .SYNOPSIS
    The audio levels Read-SubsAudioLevel would read for one stretch: noise, and speech over most of each cue moved by -Offset seconds.
    #>
    [CmdletBinding()]
    param(
        [object[]]$Cue = @(),
        [Parameter(Mandatory)][double]$Start,
        [Parameter(Mandatory)][double]$Length,
        [double]$Offset = 0
    )

    $random = New-Object System.Random ([int]$Start)
    $count = [int]($Length / 0.01)
    $levels = New-Object float[] $count
    for ($i = 0; $i -lt $count; $i++) { $levels[$i] = [float](4 * $random.NextDouble()) }
    foreach ($c in $Cue) {
        $from = [int][math]::Max(0, ($c.Start + $Offset - $Start) / 0.01)
        $to = [int][math]::Min($count, ($c.Start + 0.8 * ($c.End - $c.Start) + $Offset - $Start) / 0.01)
        for ($i = $from; $i -lt $to; $i++) { $levels[$i] += [float](3 + 6 * $random.NextDouble()) }
    }
    return , $levels
}

Export-ModuleMember -Function New-DlTestSpeechLevel, New-DlGetComicsSearch, New-DlGetComicsPost, Use-DlFakeHttp, Reset-DlFakeHttp, Register-DlPs5ToolsStub, Unregister-DlPs5ToolsStub,
    Get-DlTestMockViolation, Get-DlFakeTgAnswer, Import-DlModuleForTest, New-DlTestRoot, Remove-DlTestRoot, Get-DlFixture,
    New-DlFakeHandler, New-DlFakeResponse, New-DlTestBytes, Invoke-DlCliCaptured, Publish-DlModuleFunction,
    Set-DlModuleVariable, Get-DlModuleVariable, New-DlTestZip, Set-DlTestConfig, Add-DlFakeQBittorrent,
    Get-DlFakeQBittorrentChange
