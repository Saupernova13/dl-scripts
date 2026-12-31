# Tests for Tools/Rom/RomPs5Start.ps1 and the ps5 source's start. The console is a fake Transmission server and stubbed
# PS5Tools commands, the bot a fake Telegram server; the job store is real.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Register-DlPs5ToolsStub

    function script:Get-Request {
        [pscustomobject]@{ Query = 'game'; Region = ''; NoExtract = $false; NoSteam = $false; To = 'ps5'; Root = 'PS5 home screen'
            Plan = [pscustomobject]@{ Folder = 'ps4'; Bot = 'bot' } }
    }
    function script:Get-Result { [pscustomobject]@{ Title = 'Game [FPKG]'; SizeText = '1 GB'; DownloadCmd = '/download1' } }
    function script:Start-It {
        InModuleScope DlScripts -Parameters @{ Request = (Get-Request); Result = (Get-Result); File = $script:TorrentFile } {
            $link = New-RomPs5Link
            Connect-RomPs5 -Link $link
            Start-RomPs5Job -Result $Result -Request $Request -TorrentFile $File -Link $link
        }
    }
    # What the command runs for a pick: the console is checked, the bot asked, the job started.
    function script:Start-Pick {
        InModuleScope DlScripts -Parameters @{ Request = (Get-Request); Result = (Get-Result) } {
            $context = @{ Peer = @{ _ = 'inputPeerUser'; user_id = [long]5; access_hash = [long]6 }; Family = (Get-NswtlBotFamily) }
            & (Get-RomSource -Name ps5).Start (New-RomOption -Source ps5 -Title $Result.Title -Raw $Result) $Request $context
        }
    }
    function script:Add-Answer {
        param([string]$Method, $Arguments = @{}, [string]$Result = 'success')
        $script:Http.AddRoute("`"method`":`"$Method`"", (New-DlFakeResponse -Json @{ result = $Result; arguments = $Arguments }))
    }
    function script:New-Torrent {
        param([string]$File = 'My Game/game.pkg')
        @{ torrents = @(@{ name = @($File -split '/')[0]; sizeWhenDone = 100; files = @(@{ name = $File; length = 100 }) }) }
    }
    # The usual console: adds, lists, has room. A test adds its own answers first to change one.
    function script:Add-Console {
        param([string]$File = 'My Game/game.pkg', [long]$Free = 1GB, [switch]$Present)
        $key = if ($Present) { 'torrent-duplicate' } else { 'torrent-added' }
        Add-Answer -Method 'torrent-add' -Arguments @{ $key = @{ hashString = 'abc'; name = 'My Game' } }
        Add-Answer -Method 'torrent-get' -Arguments (New-Torrent $File)
        Add-Answer -Method 'torrent-get' -Arguments (New-Torrent 'My_Game/game.pkg')
        Add-Answer -Method 'free-space' -Arguments @{ 'size-bytes' = $Free }
        $script:Http.AddRoute('.', (New-DlFakeResponse -Json @{ result = 'success'; arguments = @{} }))
    }
    function script:Get-Sent {
        $script:Http.GetRequests() | ForEach-Object { $_.Body | ConvertFrom-Json } | Where-Object { $_.method -ne 'session-get' }
    }
}

AfterAll {
    Unregister-DlPs5ToolsStub
    Remove-Variable AtWorker, Http, TorrentBytes -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Start-RomPs5Job' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true; Set-TgDataDir }
        Set-DlModuleVariable -Name TRANSMISSION_SESSION_IDS -Value @{}
        Set-DlModuleVariable -Name PS5_LAST_ADDRESS -Value ''
        $script:Http = Use-DlFakeHttp
        $global:Http = $script:Http
        $global:AtWorker = $null
        $global:TorrentBytes = InModuleScope DlScripts { , (ConvertTo-DlBencode -Value @{ info = @{ name = 'game.pkg'; length = 100 } }) }
        $script:TorrentFile = Join-Path $TestDrive 'x.torrent'
        [System.IO.File]::WriteAllBytes($script:TorrentFile, $global:TorrentBytes)
        Mock -ModuleName DlScripts Import-DlPs5Tools { }
        Mock -ModuleName DlScripts Get-PS5Config { @{ Hosts = @('console') } }
        Mock -ModuleName DlScripts Get-TgConnection { @{} }
        Mock -ModuleName DlScripts Invoke-TgRpc { Get-DlFakeTgAnswer -Query $Query -File $global:TorrentBytes }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Mock -ModuleName DlScripts Start-DlDetachedProcess {
            $global:AtWorker = @($global:Http.GetRequests() | ForEach-Object { ($_.Body | ConvertFrom-Json).method })[-1]
            4242
        }
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'takes the .torrent from the bot, adds it paused, checks, renames, plans again, then starts the torrent and the worker' {
        $script:Http.AddRoute('"method":"session-get"', (New-DlFakeResponse -Status 409 -Text 'x' -Headers @{ 'X-Transmission-Session-Id' = 'id1' }))
        Add-Answer -Method 'session-get'
        Add-Console
        $job = Start-Pick
        # One probe for the whole start: the refused call and its repeat with the session id.
        @($script:Http.GetRequests() | Where-Object { $_.Body -like '*"session-get"*' }).Count | Should -Be 2
        @(Get-Sent).method | Should -Be @('torrent-add', 'torrent-get', 'free-space', 'torrent-rename-path', 'torrent-get', 'torrent-start-now')
        @(Get-Sent)[0].arguments.metainfo | Should -Be ([System.Convert]::ToBase64String($global:TorrentBytes))
        @(Get-Sent)[3].arguments.path | Should -Be 'My Game'
        @($script:Http.GetRequests())[-1].Headers['X-Transmission-Session-Id'] | Should -Be 'id1'
        $global:AtWorker | Should -Be 'torrent-start-now'
        $job.destination | Should -Be 'PS5 home screen'
        $job.state.kind | Should -Be 'ps5'
        $job.state.ps5Hash | Should -Be 'abc'
        $job.state.torrentName | Should -Be 'My_Game'
        $job.state.command | Should -Be '/download1'
        $job.state.items[0].source | Should -Be 'My_Game/game.pkg'
        $job.state.verified | Should -BeFalse
        $job.state.ContainsKey('hash') | Should -BeFalse
        Test-Path -LiteralPath $job.state.torrentFile | Should -BeTrue
        $open = InModuleScope DlScripts -Parameters @{ Request = (Get-Request); Result = (Get-Result) } {
            Find-RomOpenJob -Option (New-RomOption -Source ps5 -Title $Result.Title -Raw $Result) -Request $Request
        }
        $open.id | Should -Be $job.id
    }

    It 'fails clearly, before asking the bot, when the PS5 does not answer' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Fault))
        { Start-Pick } | Should -Throw '*The PS5 does not answer*'
        Should -Invoke -ModuleName DlScripts Invoke-TgRpc -Times 0 -Exactly
    }

    It 'leaves a download the PS5 already had alone' {
        Add-Console -Present
        { Start-It } | Should -Throw '*already has this download (My Game)*'
        @(Get-Sent).method | Should -Be @('torrent-add')
    }

    It 'takes the torrent off again when <Name>' -TestCases @(
        @{ Name = 'the release is refused'; File = 'G/game.7z'; Free = 1GB; Says = '*cannot unpack*' }
        @{ Name = 'there is no room'; File = 'My Game/game.pkg'; Free = 10; Says = '*needs 200 B and 10 B is free*' }
        @{ Name = 'a rename fails'; File = 'My Game/game.pkg'; Free = 1GB; Says = '*rename refused*' }
    ) {
        if ($Name -eq 'a rename fails') { Add-Answer -Method 'torrent-rename-path' -Result 'rename refused' }
        Add-Console -File $File -Free $Free
        { Start-It } | Should -Throw $Says
        $last = @(Get-Sent)[-1]
        $last.method | Should -Be 'torrent-remove'
        $last.arguments.ids | Should -Be 'abc'
        @(Get-Sent).method | Should -Not -Contain 'torrent-start-now'
        (InModuleScope DlScripts { @(Get-DlJobList).Count }) | Should -Be 0
    }

    It 'marks the job failed and takes the torrent off when the worker cannot start' {
        Add-Console
        Mock -ModuleName DlScripts Start-DlDetachedProcess { throw 'no process' }
        { Start-It } | Should -Throw 'no process'
        @(Get-Sent)[-1].method | Should -Be 'torrent-remove'
        (InModuleScope DlScripts { @(Get-DlJobList)[0].status }) | Should -Be 'failed'
    }
}
