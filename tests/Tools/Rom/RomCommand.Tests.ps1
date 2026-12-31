# Tests for the rom command (Rom.ps1, RomSources.ps1), the Telegram hand-off (RomTelegram.ps1), the telegram command
# (RomTelegramLogin.ps1) and the rom cleaner (RomClean.ps1). Every source, qBittorrent and the Telegram client are
# mocked; the real session file is never touched (a temp data root, and the client is mocked besides).

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Mock -ModuleName DlScripts Write-DlLog { }
    $script:Root = New-DlTestRoot
    $global:RomLib = Join-Path $script:Root 'roms'
    New-Item -ItemType Directory -Path $global:RomLib -Force | Out-Null

    function New-Opt {
        param([string]$Source = 'rgt', [string]$Title = 'Game (USA)', [bool]$Picked = $false, $Raw = ([pscustomobject]@{ Platform = 'ps2-iso' }))
        [pscustomobject]@{ index = 0; source = $Source; title = $Title; detail = 'd'; picked = $Picked; Raw = $Raw }
    }

    function Start-It {
        InModuleScope DlScripts -Parameters @{ R = $script:Result; Q = $script:Request; P = $script:Plan } {
            param($R, $Q, $P)
            $Q | Add-Member -NotePropertyName Plan -NotePropertyValue $P -Force
            & (Get-RomSource -Name telegram).Start ([pscustomobject]@{ Raw = $R }) $Q @{ Peer = 1; Family = 'f' }
        }
    }
}

AfterAll {
    Remove-Variable RomLib, RomStarted, RomCalls, RomCovered -Scope Global -ErrorAction SilentlyContinue
    Remove-DlTestRoot $script:Root
}

Describe 'dl rom' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-RomRoot { $global:RomLib }
        $global:RomCalls = @()
        Mock -ModuleName DlScripts Start-RomOption {
            $global:RomCalls += $Option.title
            [pscustomobject]@{ id = 'job1'; title = $Option.title; destination = 'D'; state = [pscustomobject]@{ kind = $Option.source; platform = 'ps2' } }
        }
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
        InModuleScope DlScripts -Parameters @{ Slug = $Slug; Want = $Want } {
            @($script:ROM_SOURCES.Name) | Should -Be @('rgt', 'ps2torrent', 'wiiarchive', 'telegram', 'ps5')
            $request = [pscustomobject]@{ Source = 'auto'; Slug = $Slug; To = ''; Plan = [pscustomobject]@{ Primary = 'rgt'; Fallback = $true } }
            @(Get-RomSourcesFor -Request $request).Name | Should -Be $Want
        }
    }

    It 'accepts the <Alias> platform alias' -TestCases @(@{ Alias = 'nsw' }, @{ Alias = 'ns' }, @{ Alias = 'x360' }) {
        Mock -ModuleName DlScripts Get-RomSourceOption { @{ Name = 'telegram'; Context = @{}; Error = ''; Options = @((New-Opt -Source telegram -Title 'T')) } }
        (InModuleScope DlScripts -Parameters @{ Alias = $Alias } { Invoke-DlRom -Query 'x' -Platform $Alias -List }).status | Should -Be 'listed'
    }

    It 'starts the default option and reports the job id' {
        Mock -ModuleName DlScripts Get-RomSourceOption { @{ Name = 'rgt'; Context = $null; Error = ''; Options = @((New-Opt -Title 'Other'), (New-Opt -Title 'Wanted (USA)' -Picked $true)) } }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'wanted' -Platform ps2 }
        $result.status | Should -Be 'started'
        $result.jobId | Should -Be 'job1'
        $global:RomCalls | Should -Be @('Wanted (USA)')
    }

    It 'lists numbered options and starts nothing with --list' {
        Mock -ModuleName DlScripts Get-RomSourceOption { @{ Name = 'rgt'; Context = $null; Error = ''; Options = @((New-Opt -Title 'A'), (New-Opt -Title 'B')) } }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform ps2 -List }
        $result.status | Should -Be 'listed'
        @($result.items).Count | Should -Be 2
        $result.items[1].index | Should -Be 2
        $result.items[1].label | Should -BeLike '[[]2] B | *'
        $global:RomCalls.Count | Should -Be 0
        $result.message | Should -BeLike '*dl rom "x" --platform ps2 --pick <n>'
        (InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform ps2 -Region japan -Source rgt -List }).message |
            Should -BeLike '*dl rom "x" --platform ps2 --region japan --source rgt --pick <n>'
    }

    It 'takes the numbered option with --pick and rejects a number out of range' {
        Mock -ModuleName DlScripts Get-RomSourceOption { @{ Name = 'rgt'; Context = $null; Error = ''; Options = @((New-Opt -Title 'A'), (New-Opt -Title 'B')) } }
        (InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform ps2 -Pick 2 }).status | Should -Be 'started'
        $global:RomCalls | Should -Be @('B')
        { InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform ps2 -Pick 3 } } | Should -Throw '*--pick must be between 1 and 2*'
    }

    It 'falls through to the next source when the first has nothing' {
        Mock -ModuleName DlScripts Get-RomSourceOption { if ($Source.Name -eq 'rgt') { @{ Name = 'rgt'; Context = $null; Error = 'down'; Options = @() } } else { @{ Name = 'telegram'; Context = @{}; Error = ''; Options = @((New-Opt -Source telegram -Title 'T' -Picked $true)) } } }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Platform switch -Source auto }
        $result.status | Should -Be 'started'
    }

    It 'reports notFound with the last failure when no source has anything' {
        Mock -ModuleName DlScripts Search-RetroGameTalk { throw 'The Repo asks for a login' }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'zzz' -Platform ps2 -Source rgt }
        $result.status | Should -Be 'notFound'
        $reason = InModuleScope DlScripts { (Get-RomFailureReason -Message 'The Repo asks for a login').Text }
        $result.message | Should -BeExactly "Nothing found for zzz. Last error: $reason"
    }

    It 'reports a Telegram list with no confident match as notFound, never guessing' {
        Mock -ModuleName DlScripts Get-RomSourceOption { @{ Name = 'telegram'; Context = @{}; Error = ''; Options = @((New-Opt -Source telegram -Title 'Unrelated')) } }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'zzz' -Platform switch -Source telegram }
        $result.status | Should -Be 'notFound'
        $result.message | Should -Match '--pick'
        $global:RomCalls.Count | Should -Be 0
    }

    It 'reports upToDate when the game is already in the console folder' {
        $folder = Join-Path $global:RomLib 'ps2'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'Wanted Game.iso') -Value 'x'
        Mock -ModuleName DlScripts Get-RomSourceOption { @{ Name = 'rgt'; Context = $null; Error = ''; Options = @((New-Opt -Title 'Wanted Game (USA)' -Picked $true -Raw ([pscustomobject]@{ Platform = 'ps2-iso' }))) } }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'wanted game' -Platform ps2 }
        $result.status | Should -Be 'upToDate'
        $global:RomCalls.Count | Should -Be 0
    }

    It 'refuses --source telegram without a platform as a usage error' {
        { InModuleScope DlScripts { Invoke-DlRom -Query 'x' -Source telegram } } | Should -Throw
    }
}

Describe 'dl rom --to ps5' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true; Set-TgDataDir }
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
        InModuleScope DlScripts {
            Set-DlCredential -Name telegram -UserName '123' -Secret (ConvertTo-SecureString 'hash' -AsPlainText -Force)
            (Get-TgSession).userId = 7
            Save-TgSession
        }
        Mock -ModuleName DlScripts Get-TgConnection { @{} }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Mock -ModuleName DlScripts Invoke-TgRpc {
            Get-DlFakeTgAnswer -Query $Query -Reply "Found torrents: 2`n`nGame [1 GB]`n/download1 /cover1`n`nGame [FPKG] [1 GB]`n/download2 /cover2"
        }
        $result = InModuleScope DlScripts { Invoke-DlRom -Query 'game' -Platform ps4 -To ps5 -List }
        $result.status | Should -Be 'listed'
        $result.destination | Should -Be 'PS5 home screen'
        $result.message | Should -BeLike '*--platform ps4 --to ps5 --pick <n>*'
        $result.source | Should -Be 'telegram'
        $result.items[0].source | Should -Be 'telegram'
        $result.items[1].picked | Should -BeTrue
        $result.items[0].picked | Should -BeFalse
        Test-Path -LiteralPath $global:RomLib -PathType Container | Should -BeTrue
        @(Get-ChildItem -LiteralPath $global:RomLib -Filter 'ps4').Count | Should -Be 0
    }

    It 'makes no folder of a PS5 job but keeps its .torrent' {
        $targets = InModuleScope DlScripts {
            Write-DlTextFile -Path (Get-DlConfigPath) -Content (@{ destinations = @{ rom = $global:RomLib } } | ConvertTo-Json)
            Clear-DlConfigCache
            $dir = Join-Path (Join-Path (Get-DlDataRoot) 'telegram') 'torrents'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $file = Join-Path $dir 'ps5.torrent'
            Set-Content -LiteralPath $file -Value 'd4:infoe'
            $job = New-DlJob -Tool 'rom' -Title 'P' -Destination 'PS5 home screen' -Unit bytes -State @{ kind = 'ps5'; torrentFile = $file }
            $job.status = 'failed'; Save-DlJob -Job $job
            @(Get-RomCleanTarget | ForEach-Object { $_.Path })
            Remove-Item -LiteralPath (Get-DlConfigPath)
            Clear-DlConfigCache
        }
        ($targets | Where-Object { $_ -like '*ps5.torrent' }).Count | Should -Be 0
    }
}

Describe 'The Telegram hand-off' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-DlQBittorrentUrl { 'http://q' }
        Mock -ModuleName DlScripts Test-QBittorrentRunning { $true }
        Mock -ModuleName DlScripts Get-TgRomTorrent { @{ Path = (Join-Path $env:DL_DATA_HOME 'x.torrent') } }
        Mock -ModuleName DlScripts Start-DlJob { }
        Mock -ModuleName DlScripts Add-RomTorrent { @{ Hash = 'abc'; AlreadyPresent = $false } }
        $script:Request = [pscustomobject]@{ Query = 'mk8'; Region = ''; NoExtract = $false; NoSteam = $false; Root = $global:RomLib }
        $script:Plan = [pscustomobject]@{ Folder = 'switch'; Bot = 'bot'; TgKey = 'switch' }
        $script:Result = [pscustomobject]@{ Title = 'Mario Kart 8'; SizeText = '14 GB'; DownloadCmd = '/download1' }
    }

    It 'records the torrent hash, owned, and the staging folder beside the ROMs' {
        $job = Start-It
        $job.state.hash | Should -Be 'abc'
        $job.state.owned | Should -BeTrue
        $job.state.savePath | Should -Be (Join-Path (Join-Path $global:RomLib '.dl-rom-torrent') 'switch')
        $job.destination | Should -Be (Join-Path $global:RomLib 'switch')
        Should -Invoke -ModuleName DlScripts Start-DlJob -Times 1
    }

    It 'records a torrent qBittorrent already had as not owned' {
        Mock -ModuleName DlScripts Add-RomTorrent { @{ Hash = 'abc'; AlreadyPresent = $true } }
        (Start-It).state.owned | Should -BeFalse
    }

    It 'fails clearly, before asking the bot, when qBittorrent is not running' {
        Mock -ModuleName DlScripts Test-QBittorrentRunning { $false }
        { Start-It } | Should -Throw "*qBittorrent's Web UI is not reachable*"
        Should -Invoke -ModuleName DlScripts Get-TgRomTorrent -Times 0
    }

    It 'marks the job failed when qBittorrent refuses the torrent' {
        Mock -ModuleName DlScripts Add-RomTorrent { throw 'refused' }
        { Start-It } | Should -Throw 'refused'
        $job = InModuleScope DlScripts { @(Get-DlJobList | Where-Object { $_.title -eq 'Mario Kart 8' })[0] }
        $job.effectiveStatus | Should -Be 'failed'
        $job.message | Should -Match 'Could not add the torrent'
    }
}

Describe 'The Telegram search' {

    It 'tells the client when the results so far cover the query' {
        Mock -ModuleName DlScripts Initialize-RomTelegram { }
        Mock -ModuleName DlScripts Get-TgSession { [pscustomobject]@{ userId = 1 } }
        Mock -ModuleName DlScripts Set-TgBotSendGap { }
        Mock -ModuleName DlScripts Get-NswtlBotFamily { 'f' }
        Mock -ModuleName DlScripts Connect-Telegram { }
        Mock -ModuleName DlScripts Resolve-TgPeer { 1 }
        Mock -ModuleName DlScripts Find-TgRomResults {
            $global:RomCovered = @(
                (& $EnoughResults @([pscustomobject]@{ Title = 'Mario Kart 8'; Truncated = $false })),
                (& $EnoughResults @([pscustomobject]@{ Title = 'Zelda'; Truncated = $false })))
            [pscustomobject]@{ Kind = 'results'; Text = ''; Results = @(); Total = 0; Pages = 1 }
        }
        InModuleScope DlScripts { [void](Search-RomTelegram -Query 'mario kart' -Plan ([pscustomobject]@{ Bot = 'b'; Folder = 'switch' })) }
        $global:RomCovered | Should -Be @($true, $false)
    }
}

Describe 'dl telegram' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-DlCredential { [pscustomobject]@{ UserName = '1'; Secret = (ConvertTo-SecureString 'hash' -AsPlainText -Force) } }
        Mock -ModuleName DlScripts Set-TgCredentials { }
        Mock -ModuleName DlScripts Get-TgSession { [pscustomobject]@{ userId = 0 } }
    }

    It 'is registered' {
        (InModuleScope DlScripts { Get-DlCommand -Name 'telegram' }).Function | Should -Be 'Invoke-DlTelegram'
    }

    It 'sends a code for --phone, and says how to finish' {
        Mock -ModuleName DlScripts Send-TgLoginCode { [pscustomobject]@{ LoggedIn = $false; Phone = '27821234567'; DeliveryType = 'app'; CodeLength = 5 } }
        $result = InModuleScope DlScripts { Invoke-DlTelegram -Action login -Phone '+27821234567' }
        $result.status | Should -Be 'saved'
        $result.message | Should -Match 'dl telegram login --code'
        $result.data.loggedIn | Should -BeFalse
    }

    It 'asks for --password when two-step verification is needed' {
        Mock -ModuleName DlScripts Complete-TgLogin { [pscustomobject]@{ LoggedIn = $false; PasswordNeeded = $true; User = $null } }
        { InModuleScope DlScripts { Invoke-DlTelegram -Action login -Code '12345' } } | Should -Throw '*--password*'
    }

    It 'finishes a login with the code' {
        Mock -ModuleName DlScripts Complete-TgLogin { [pscustomobject]@{ LoggedIn = $true; PasswordNeeded = $false; User = [pscustomobject]@{ id = 5; username = 'me'; first_name = 'A'; last_name = 'B' } } }
        $result = InModuleScope DlScripts { Invoke-DlTelegram -Action login -Code '12345' }
        $result.status | Should -Be 'saved'
        $result.message | Should -Match 'Logged in as A B \(@me\)'
    }

    It 'asks for a phone when login is given nothing and nobody is logged in' {
        { InModuleScope DlScripts { Invoke-DlTelegram -Action login } } | Should -Throw '*--phone*'
    }

    It 'reports status as listed when logged in and notFound when not' {
        Mock -ModuleName DlScripts Get-TgStatus { [pscustomobject]@{ loggedIn = $true; id = 5; username = 'me'; firstName = 'A'; lastName = 'B'; phone = '27' } }
        (InModuleScope DlScripts { Invoke-DlTelegram -Action status }).status | Should -Be 'listed'
        Mock -ModuleName DlScripts Get-TgStatus { [pscustomobject]@{ loggedIn = $false; reason = 'no session' } }
        (InModuleScope DlScripts { Invoke-DlTelegram -Action status }).status | Should -Be 'notFound'
    }

    It 'does not need the credential to say it is not logged in, but login does' {
        Mock -ModuleName DlScripts Get-DlCredential { throw 'No credential named telegram. Run: dl credential set telegram' }
        Mock -ModuleName DlScripts Get-TgStatus { [pscustomobject]@{ loggedIn = $false; reason = 'no session' } }
        (InModuleScope DlScripts { Invoke-DlTelegram -Action status }).status | Should -Be 'notFound'
        { InModuleScope DlScripts { Invoke-DlTelegram -Action login -Phone '+1' } } | Should -Throw '*dl credential set telegram*'
    }

    It 'logs out' {
        Mock -ModuleName DlScripts Invoke-TgLogout { [pscustomobject]@{ RemoteLogout = $true } }
        (InModuleScope DlScripts { Invoke-DlTelegram -Action logout }).message | Should -Be 'Logged out and session deleted.'
    }
}

Describe 'The rom cleaner' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-RomRoot { $global:RomLib }
    }

    It 'has nothing to offer when there are no jobs, no folders and no caches' {
        $old = $env:DL_DATA_HOME
        $env:DL_DATA_HOME = Join-Path $script:Root 'empty-data'
        try { @(InModuleScope DlScripts { Get-RomCleanTarget }).Count | Should -Be 0 } finally { $env:DL_DATA_HOME = $old }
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
