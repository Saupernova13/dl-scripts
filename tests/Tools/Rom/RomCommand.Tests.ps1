# Tests for the rom command (Rom.ps1, RomSources.ps1), the Telegram hand-off (RomTelegram.ps1), the telegram command
# (RomTelegramLogin.ps1) and the rom cleaner (RomClean.ps1). Everything inside the module runs: The Repo and
# qBittorrent are fake HTTP, the bot and the account are a fake Telegram server, and no worker process starts.
# Each test has its own root for the config, the credential, the session, the jobs and the ROM library.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest

    function Set-RomConfig {
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' }; destinations = @{ rom = $global:RomLib }
            rom = @{ telegramMinSendGapSec = 0; telegramMaxPages = 2; ps2TorrentEnabled = $false } }
        InModuleScope DlScripts { Get-RomRoot } | Should -BeLike "$($script:Root)*"
    }

    function Set-TgLogin {
        InModuleScope DlScripts {
            Set-DlCredential -Name telegram -UserName '123' -Secret (ConvertTo-SecureString 'hash' -AsPlainText -Force)
        }
    }

    function Set-TgSessionValue {
        param([hashtable]$Value)
        InModuleScope DlScripts -Parameters @{ Value = $Value } {
            param($Value)
            $session = Get-TgSession
            foreach ($key in $Value.Keys) { $session[$key] = $Value[$key] }
            Save-TgSession
        }
    }

    # The Repo's search answers with these result cards; every game page is the fixture, with one download link.
    function Set-Repo {
        param([string[]]$Title = @(), [int]$Status = 200)
        $cards = foreach ($name in $Title) {
            $url = "https://retrogametalk.com/repo/ps2-iso/$(($name -replace '\W+', '-').ToLowerInvariant())/"
            "<div class=`"game-container`"><a class=`"cover-link`" href=`"$url`"></a><div class=`"game-title`">$name</div></div>"
        }
        $repo = New-DlFakeHandler
        $repo.AddRoute('\?s=', (New-DlFakeResponse -Status $Status -Text "<div class=`"games-loop`">$($cards -join '')</div>"))
        $repo.AddRoute('ajax\.php', (New-DlFakeResponse -Text '<a href="https://dl.test/game">Game (USA).zip</a>'))
        $repo.AddRoute('.', (New-DlFakeResponse -Text (Get-DlFixture -Area rom -Name 'game-page.html' -Raw)))
        $global:RomRepo = $repo
    }

    # The bot answers a query with these "Title [size]" entries.
    function Set-Bot {
        param([string[]]$Title)
        $entries = for ($i = 0; $i -lt $Title.Count; $i++) { "$($Title[$i]) [1 GB]`n/download$($i + 1) /cover$($i + 1)" }
        $global:RomReply = "Found torrents: $($Title.Count)`n`n$($entries -join "`n`n")"
    }

    function Start-It {
        InModuleScope DlScripts -Parameters @{ R = $script:Result; Q = $script:Request; P = $script:Plan } {
            param($R, $Q, $P)
            $Q | Add-Member -NotePropertyName Plan -NotePropertyValue $P -Force
            $context = @{ Peer = @{ _ = 'inputPeerUser'; user_id = [long]5; access_hash = [long]6 }; Family = (Get-NswtlBotFamily) }
            & (Get-RomSource -Name telegram).Start ([pscustomobject]@{ Raw = $R }) $Q $context
        }
    }

    function Get-RomJobs { InModuleScope DlScripts { @(Get-DlJobList) } }
}

AfterAll {
    Remove-Variable RomLib, RomRepo, RomReply, RomPressed, TorrentBytes -Scope Global -ErrorAction SilentlyContinue
}

Describe 'dl rom' {

    BeforeEach {
        $script:Root = New-DlTestRoot
        $global:RomLib = Join-Path $script:Root 'roms'
        New-Item -ItemType Directory -Path $global:RomLib -Force | Out-Null
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true; Set-TgDataDir; Reset-RgtSession }
        Set-RomConfig
        Set-TgLogin
        Set-TgSessionValue @{ userId = 7 }
        Set-Repo
        Set-Bot
        Mock -ModuleName DlScripts New-DlHttpClientHandler { $global:RomRepo }
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Mock -ModuleName DlScripts Get-TgConnection { @{} }
        Mock -ModuleName DlScripts Invoke-TgRpc { Get-DlFakeTgAnswer -Query $Query -Reply $global:RomReply }
    }
    AfterEach {
        InModuleScope DlScripts { Reset-RgtSession; Set-TgDataDir }
        Remove-DlTestRoot $script:Root
    }

    It 'is registered with a worker' {
        $command = InModuleScope DlScripts { Get-DlCommand -Name 'rom' }
        $command.Function | Should -Be 'Invoke-DlRom'
        $command.Worker | Should -Be 'Invoke-DlRomJob'
    }

    It 'tries the four sources in order for <Slug> on auto with a fallback' -TestCases @(
        @{ Slug = 'ps2-iso'; Want = @('rgt', 'ps2torrent', 'telegram') }
        @{ Slug = 'wii-iso'; Want = @('rgt', 'wiiarchive', 'telegram') }
    ) {
        # The other tests switch the PS2 archive off; here it is on, as by default.
        Set-DlTestConfig @{ destinations = @{ rom = $global:RomLib } }
        InModuleScope DlScripts -Parameters @{ Slug = $Slug; Want = $Want } {
            @($script:ROM_SOURCES.Name) | Should -Be @('rgt', 'ps2torrent', 'wiiarchive', 'telegram', 'ps5')
            $request = [pscustomobject]@{ Source = 'auto'; Slug = $Slug; To = ''; Plan = [pscustomobject]@{ Primary = 'rgt'; Fallback = $true } }
            @(Get-RomSourcesFor -Request $request).Name | Should -Be $Want
        }
    }

    It 'accepts the <Alias> platform alias' -TestCases @(@{ Alias = 'nsw' }, @{ Alias = 'ns' }, @{ Alias = 'x360' }) {
        Set-Bot 'T'
        (InModuleScope DlScripts -Parameters @{ Alias = $Alias } { Invoke-DlRom -Query 'x' -Platform $Alias -List }).status | Should -Be 'listed'
    }

    It 'starts the default option and reports the job id' {
        Set-Repo -Title 'Other', 'Wanted (USA)'
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'wanted' -Platform ps2 }
        $result.status | Should -Be 'started'
        $job = @(Get-RomJobs)
        $job.Count | Should -Be 1
        $result.jobId | Should -Be $job[0].id
        $job[0].title | Should -Be 'Wanted (USA)'
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
    }

    It 'lists numbered options and starts nothing with --list' {
        Set-Repo -Title 'A', 'B'
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform ps2 -List }
        $result.status | Should -Be 'listed'
        @($result.items).Count | Should -Be 2
        $result.items[1].index | Should -Be 2
        $result.items[1].label | Should -BeLike '[[]2] B | *'
        @(Get-RomJobs).Count | Should -Be 0
        $result.message | Should -BeLike '*dl rom "x" --platform ps2 --pick <n>'
        (InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform ps2 -Region japan -Source rgt -List }).message |
            Should -BeLike '*dl rom "x" --platform ps2 --region japan --source rgt --pick <n>'
    }

    It 'takes the numbered option with --pick and rejects a number out of range' {
        Set-Repo -Title 'A', 'B'
        (InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform ps2 -Pick 2 }).status | Should -Be 'started'
        @(Get-RomJobs | ForEach-Object { $_.title }) | Should -Be @('B')
        { InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform ps2 -Pick 3 } } | Should -Throw '*--pick must be between 1 and 2*'
    }

    It 'falls through to the next source when the first has nothing' {
        Set-Repo -Status 403
        Set-Bot 'Wanted Game'
        $global:TorrentBytes = InModuleScope DlScripts { , (ConvertTo-DlBencode -Value @{ info = @{ name = 'w'; length = 1 } }) }
        Mock -ModuleName DlScripts Invoke-TgRpc { Get-DlFakeTgAnswer -Query $Query -Reply $global:RomReply -File $global:TorrentBytes }
        $script:Http = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Http
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent @{ hash = 'x' }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'wanted game' -Platform ps2 }
        $result.status | Should -Be 'started'
        @(Get-RomJobs)[0].state.kind | Should -Be 'telegram'
        Reset-DlFakeHttp
    }

    It 'reports notFound with the last failure when no source has anything' {
        Set-Repo -Status 403
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'zzz' -Platform ps2 -Source rgt }
        $result.status | Should -Be 'notFound'
        $result.message | Should -BeExactly 'Nothing found for zzz. Last error: RetroGameTalk refused the request (403) - the site may have started gating The Repo.'
    }

    It 'reports a Telegram list with no confident match as notFound, never guessing' {
        Set-Bot 'Unrelated'
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'zzz' -Platform switch -Source telegram }
        $result.status | Should -Be 'notFound'
        $result.message | Should -Match '--pick'
        @(Get-RomJobs).Count | Should -Be 0
    }

    It 'reports upToDate when the game is already in the console folder' {
        $folder = Join-Path $global:RomLib 'ps2'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'Wanted Game.iso') -Value 'x'
        Set-Repo -Title 'Wanted Game (USA)'
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'wanted game' -Platform ps2 }
        $result.status | Should -Be 'upToDate'
        @(Get-RomJobs).Count | Should -Be 0
    }

    It 'refuses --source telegram without a platform as a usage error' {
        { InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Source telegram } } | Should -Throw
    }
}

Describe 'dl rom --to ps5' {

    BeforeEach {
        $script:Root = New-DlTestRoot
        $global:RomLib = Join-Path $script:Root 'roms'
        New-Item -ItemType Directory -Path $global:RomLib -Force | Out-Null
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true; Set-TgDataDir }
        Set-RomConfig
    }
    AfterEach {
        InModuleScope DlScripts { Set-TgDataDir }
        Remove-DlTestRoot $script:Root
    }

    It 'refuses <Name> as a usage error' -TestCases @(
        @{ Name = 'no platform'; Extra = @{}; Says = '*needs --platform*' }
        @{ Name = 'a platform without a PS5 rule'; Extra = @{ Platform = 'n64' }; Says = '*cannot take*ps4, ps5*' }
        @{ Name = 'The Repo'; Extra = @{ Platform = 'ps2'; Source = 'rgt' }; Says = '*--source*' }
        @{ Name = '--dest'; Extra = @{ Platform = 'ps2'; Dest = 'x' }; Says = '*--dest*' }
        @{ Name = '--no-extract'; Extra = @{ Platform = 'ps2'; NoExtract = $true }; Says = '*--no-extract*' }
    ) {
        { InModuleScope DlScripts -Parameters @{ Extra = $Extra } { Invoke-DlRom -Query 'x' -To ps5 @Extra } } | Should -Throw $Says
    }

    It 'asks the bot, without a ROM library, and lists with the flags to pick by' {
        Set-TgLogin
        Set-TgSessionValue @{ userId = 7 }
        Set-Bot 'Game', 'Game [FPKG]'
        Mock -ModuleName DlScripts Get-TgConnection { @{} }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Mock -ModuleName DlScripts Invoke-TgRpc { Get-DlFakeTgAnswer -Query $Query -Reply $global:RomReply }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'game' -Platform ps4 -To ps5 -List }
        $result.status | Should -Be 'listed'
        $result.destination | Should -Be 'PS5 home screen'
        $result.message | Should -BeLike '*--platform ps4 --to ps5 --pick <n>*'
        $result.source | Should -Be 'ps5'
        $result.items[0].source | Should -Be 'ps5'
        $result.items[1].picked | Should -BeTrue
        $result.items[0].picked | Should -BeFalse
        @(Get-ChildItem -LiteralPath $global:RomLib -Filter 'ps4').Count | Should -Be 0
    }

    It 'makes no folder of a PS5 job but keeps its .torrent' {
        $targets = InModuleScope DlScripts {
            $dir = Join-Path (Join-Path (Get-DlDataRoot) 'telegram') 'torrents'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $file = Join-Path $dir 'ps5.torrent'
            Set-Content -LiteralPath $file -Value 'd4:infoe'
            $job = New-DlJob -Tool 'rom' -Title 'P' -Destination 'PS5 home screen' -Unit bytes -State @{ kind = 'ps5'; torrentFile = $file }
            $job.status = 'failed'; Save-DlJob -Job $job
            @(Get-RomCleanTarget | ForEach-Object { $_.Path })
        }
        ($targets | Where-Object { $_ -like '*ps5.torrent' }).Count | Should -Be 0
    }
}

Describe 'The Telegram hand-off' {

    BeforeEach {
        $script:Root = New-DlTestRoot
        $global:RomLib = Join-Path $script:Root 'roms'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true; Set-TgDataDir }
        Set-RomConfig
        Set-TgLogin
        $global:TorrentBytes = InModuleScope DlScripts { , (ConvertTo-DlBencode -Value @{ info = @{ name = 'mk8'; length = 100 } }) }
        $script:Hash = InModuleScope DlScripts { Get-DlTorrentInfoHash -Bytes $global:TorrentBytes }
        Mock -ModuleName DlScripts Get-TgConnection { @{} }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Mock -ModuleName DlScripts Invoke-TgRpc { Get-DlFakeTgAnswer -Query $Query -File $global:TorrentBytes }
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
        $script:Http = Use-DlFakeHttp
        $script:Request = [pscustomobject]@{ Query = 'mk8'; Region = ''; NoExtract = $false; NoSteam = $false; Root = $global:RomLib }
        $script:Plan = [pscustomobject]@{ Folder = 'switch'; Bot = 'bot'; TgKey = 'switch' }
        $script:Result = [pscustomobject]@{ Title = 'Mario Kart 8'; SizeText = '14 GB'; DownloadCmd = '/download1' }
        # Not listed before the add, listed after it.
        function Add-NewTorrent {
            Add-DlFakeQBittorrent -Handler $script:Http
            Add-DlFakeQBittorrent -Handler $script:Http -Torrent @{ hash = $script:Hash }
        }
    }
    AfterEach {
        Reset-DlFakeHttp
        InModuleScope DlScripts { Set-TgDataDir }
        Remove-DlTestRoot $script:Root
    }

    It 'records the torrent hash, owned, and the staging folder beside the ROMs' {
        Add-NewTorrent
        $job = Start-It
        $job.state.hash | Should -Be $script:Hash
        $job.state.owned | Should -BeTrue
        $job.state.savePath | Should -Be (Join-Path (Join-Path $global:RomLib '.dl-rom-torrent') 'switch')
        $job.destination | Should -Be (Join-Path $global:RomLib 'switch')
        @(Get-DlFakeQBittorrentChange -Handler $script:Http) -like 'add *' | Should -HaveCount 1
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
    }

    It 'records a torrent qBittorrent already had as not owned' {
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent @{ hash = $script:Hash }
        (Start-It).state.owned | Should -BeFalse
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
    }

    It 'fails clearly, before asking the bot, when qBittorrent is not running' {
        { Start-It } | Should -Throw "*qBittorrent's Web UI is not reachable*"
        Should -Invoke -ModuleName DlScripts Invoke-TgRpc -Times 0
    }

    It 'marks the job failed when qBittorrent refuses the torrent' {
        # Queued first on the same route, so the add gets this and not the helper's Ok.
        $script:Http.AddRoute('^POST http://qbit/api/v2/torrents/add', (New-DlFakeResponse -Status 415))
        Add-DlFakeQBittorrent -Handler $script:Http
        { Start-It } | Should -Throw
        $job = @(Get-RomJobs)[0]
        $job.effectiveStatus | Should -Be 'failed'
        $job.message | Should -Match 'Could not add the torrent'
    }
}

Describe 'The Telegram search' {

    BeforeEach {
        $script:Root = New-DlTestRoot
        $global:RomLib = Join-Path $script:Root 'roms'
        $global:RomPressed = 0
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true; Set-TgDataDir }
        Set-RomConfig
        Set-TgLogin
        Set-TgSessionValue @{ userId = 7 }
        Mock -ModuleName DlScripts Get-TgConnection { @{} }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        # A two-page list: the bot turns the page by editing its message.
        Mock -ModuleName DlScripts Invoke-TgRpc {
            if ($Query._ -eq 'messages.getBotCallbackAnswer') { $global:RomPressed++; return @{} }
            $title = if ($global:RomPressed) { 'Metroid' } else { 'Mario Kart 8' }
            $answer = Get-DlFakeTgAnswer -Query $Query -Reply "Found torrents: 2`n`n$title [1 GB]`n/download$($global:RomPressed + 1) /cover1"
            if ($Query._ -eq 'messages.getHistory' -and $Query.limit -ne 1) {
                $answer.messages[0].reply_markup = @{ _ = 'replyInlineMarkup'; rows = @(@{ _ = 'keyboardInlineButtonRow'; buttons = @(
                                @{ _ = 'keyboardInlineButton'; text = '2'; type = @{ _ = 'inlineButtonTypeCallback'; data = [byte[]](2) } }) }) }
            }
            $answer
        }
    }
    AfterEach {
        InModuleScope DlScripts { Set-TgDataDir }
        Remove-DlTestRoot $script:Root
    }

    It 'turns <Pages> page(s) for "<Query>": it stops once the results cover the query' -TestCases @(
        @{ Query = 'mario kart'; Pages = 1 }
        @{ Query = 'metroid'; Pages = 2 }
    ) {
        $search = InModuleScope DlScripts -Parameters @{ Query = $Query } { param($Query) Search-RomTelegram -Query $Query -Plan ([pscustomobject]@{ Bot = 'b'; Folder = 'switch' }) }
        $search.Pages | Should -Be $Pages
        $global:RomPressed | Should -Be ($Pages - 1)
    }
}

Describe 'dl telegram' {

    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true; Set-TgDataDir }
        Mock -ModuleName DlScripts Get-TgConnection { @{} }
        Mock -ModuleName DlScripts Invoke-TgRpc {
            switch ($Query._) {
                'auth.sendCode' { return @{ _ = 'auth.sentCode'; phone_code_hash = 'h'; type = @{ _ = 'auth.sentCodeTypeApp'; length = 5 } } }
                'auth.signIn' {
                    if ($Query.phone_code -eq '2fa') { $e = New-Object System.Exception 'password needed'; $e.Data['tgError'] = 'SESSION_PASSWORD_NEEDED'; throw $e }
                    return @{ _ = 'auth.authorization'; user = @{ id = [long]5 } }
                }
                'users.getUsers' { return @{ _ = 'user'; id = [long]5; username = 'me'; first_name = 'A'; last_name = 'B'; phone = '27' } }
                'auth.logOut' { return @{ _ = 'auth.loggedOut' } }
            }
            throw "The fake Telegram server does not know $($Query._)."
        }
    }
    AfterEach {
        InModuleScope DlScripts { Set-TgDataDir }
        Remove-DlTestRoot $script:Root
    }

    It 'is registered' {
        (InModuleScope DlScripts { Get-DlCommand -Name 'telegram' }).Function | Should -Be 'Invoke-DlTelegram'
    }

    It 'sends a code for --phone, and says how to finish' {
        Set-TgLogin
        $result = InModuleScope DlScripts { Invoke-DlTelegram -Action login -Phone '+27821234567' }
        $result.status | Should -Be 'saved'
        $result.message | Should -Match 'dl telegram login --code'
        $result.data.loggedIn | Should -BeFalse
        (InModuleScope DlScripts { (Get-TgSession -Reload).phoneCodeHash }) | Should -Be 'h'
    }

    It 'asks for --password when two-step verification is needed' {
        Set-TgLogin
        Set-TgSessionValue @{ phone = '27821234567'; phoneCodeHash = 'h' }
        { InModuleScope DlScripts { Invoke-DlTelegram -Action login -Code '2fa' } } | Should -Throw '*--password*'
    }

    It 'finishes a login with the code' {
        Set-TgLogin
        Set-TgSessionValue @{ phone = '27821234567'; phoneCodeHash = 'h' }
        $result = InModuleScope DlScripts { Invoke-DlTelegram -Action login -Code '12345' }
        $result.status | Should -Be 'saved'
        $result.message | Should -Match 'Logged in as A B \(@me\)'
        (InModuleScope DlScripts { (Get-TgSession -Reload).userId }) | Should -Be '5'
    }

    It 'asks for a phone when login is given nothing and nobody is logged in' {
        Set-TgLogin
        { InModuleScope DlScripts { Invoke-DlTelegram -Action login } } | Should -Throw '*--phone*'
    }

    It 'reports status as listed when logged in and notFound when not' {
        Set-TgLogin
        (InModuleScope DlScripts { Invoke-DlTelegram -Action status }).status | Should -Be 'notFound'
        Set-TgSessionValue @{ userId = '5' }
        (InModuleScope DlScripts { Invoke-DlTelegram -Action status }).status | Should -Be 'listed'
    }

    It 'does not need the credential to say it is not logged in, but login does' {
        (InModuleScope DlScripts { Invoke-DlTelegram -Action status }).status | Should -Be 'notFound'
        { InModuleScope DlScripts { Invoke-DlTelegram -Action login -Phone '+1' } } | Should -Throw '*dl credential set telegram*'
    }

    It 'logs out' {
        Set-TgLogin
        Set-TgSessionValue @{ userId = '5' }
        (InModuleScope DlScripts { Invoke-DlTelegram -Action logout }).message | Should -Be 'Logged out and session deleted.'
        (InModuleScope DlScripts { Get-TgSessionPath }) | Should -Not -Exist
    }
}

Describe 'The rom cleaner' {

    BeforeEach {
        $script:Root = New-DlTestRoot
        $global:RomLib = Join-Path $script:Root 'roms'
        New-Item -ItemType Directory -Path $global:RomLib -Force | Out-Null
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-RomConfig
    }
    AfterEach { Remove-DlTestRoot $script:Root }

    It 'has nothing to offer when there are no jobs, no folders and no caches' {
        @(InModuleScope DlScripts { Get-RomCleanTarget }).Count | Should -Be 0
    }

    It 'offers dead working folders and caches, and keeps those of a job that is not completed' {
        $targets = InModuleScope DlScripts {
            $running = New-DlJob -Tool 'rom' -Title 'R' -Destination (Join-Path $global:RomLib 'ps2') -Unit bytes -State @{ savePath = (Join-Path (Join-Path $global:RomLib '.dl-rom-torrent') 'ps2') }
            $running.status = 'running'; $running.pid = $PID; Save-DlJob -Job $running
            $old = Join-Path (Get-DlDataRoot) 'rom-work'
            foreach ($name in $running.id, 'deadjob') { New-Item -ItemType Directory -Path (Join-Path $old $name) -Force | Out-Null }
            foreach ($name in 'ps2', 'n3ds', $running.id, 'deadwork') { New-Item -ItemType Directory -Path (Join-Path (Join-Path $global:RomLib '.dl-rom-torrent') $name) -Force | Out-Null }
            New-Item -ItemType Directory -Path (Join-Path (Get-DlDataRoot) 'cache') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path (Get-DlDataRoot) 'cache/ps2-index.json') -Value '{}'
            @{ Paths = @(Get-RomCleanTarget | ForEach-Object { $_.Path }); Id = $running.id }
        }
        $paths = $targets.Paths
        ($paths -join "|") | Should -Match "deadjob"
        ($paths -join '|') | Should -Match 'ps2-index.json'
        ($paths | Where-Object { $_ -like '*.dl-rom-torrent*n3ds' }).Count | Should -Be 1
        ($paths | Where-Object { $_ -like '*.dl-rom-torrent*deadwork' }).Count | Should -Be 1
        ($paths | Where-Object { $_ -like '*.dl-rom-torrent*ps2' }).Count | Should -Be 0
        # The running job's working folder is beside the ROMs now; what is left in the old folder is nobody's.
        ($paths | Where-Object { $_ -like "*.dl-rom-torrent*$($targets.Id)" }).Count | Should -Be 0
        ($paths | Where-Object { $_ -like "*rom-work*$($targets.Id)" }).Count | Should -Be 1
    }

    It 'offers bot .torrent files of finished jobs and keeps the one a resumable job re-adds from' {
        $targets = InModuleScope DlScripts {
            $dir = Join-Path (Join-Path (Get-DlDataRoot) 'telegram') 'torrents'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $live = Join-Path $dir 'live.torrent'
            $done = Join-Path $dir 'done.torrent'
            foreach ($file in $live, $done) { Set-Content -LiteralPath $file -Value 'd4:infoe' }
            $failed = New-DlJob -Tool 'rom' -Title 'F' -Destination (Join-Path $global:RomLib 'ps5') -Unit bytes -State @{ torrentFile = $live }
            $failed.status = 'failed'; Save-DlJob -Job $failed
            @(Get-RomCleanTarget | ForEach-Object { $_.Path })
        }
        ($targets | Where-Object { $_ -like '*done.torrent' }).Count | Should -Be 1
        ($targets | Where-Object { $_ -like '*live.torrent' }).Count | Should -Be 0
    }
}
