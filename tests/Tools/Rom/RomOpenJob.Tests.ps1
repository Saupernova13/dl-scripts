# Starting the same rom option twice must give one job. The starters, the lookup (Find-RomOpenJob) and the job
# store are real; The Repo, the bot and qBittorrent are fakes, and no worker process starts.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Start-It {
        param($Option, [string]$VitaBuild = 'any', [string]$To = '')
        InModuleScope DlScripts -Parameters @{ Option = $Option; Root = $script:Library; VitaBuild = $VitaBuild; To = $To } {
            $request = [pscustomobject]@{ Root = $(if ($To) { 'PS5 switch' } else { $Root }); Slug = 'ps2-iso'; Platform = 'ps2'; VitaBuild = $VitaBuild; Plan = [pscustomobject]@{ Folder = 'switch'; Bot = 'bot'; TgKey = 'switch' }; To = $To
                Query = 'kh2'; Region = ''; NoExtract = $false; NoSteam = $true }
            $context = @{ Index = @{ infohash_v1 = ('d' * 40) }; Peer = @{ _ = 'inputPeerUser'; user_id = [long]5; access_hash = [long]6 }; Family = (Get-NswtlBotFamily) }
            Start-RomOption -Option $Option -Request $request -Context $context
        }
    }
    function script:New-Option {
        param([string]$Source, $Raw)
        [pscustomobject]@{ index = 0; source = $Source; title = 'Kingdom Hearts II'; detail = 'd'; picked = $false; Raw = $Raw }
    }
}

Describe 'Start-RomOption with an unfinished job' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'roms'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true; Set-TgDataDir; Reset-RgtSession }
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' }; destinations = @{ rom = $script:Library }; rom = @{ telegramMinSendGapSec = 0 } }
        InModuleScope DlScripts { Get-RomRoot } | Should -BeLike "$($script:Root)*"
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $global:TorrentBytes = InModuleScope DlScripts { , (ConvertTo-DlBencode -Value @{ info = @{ name = 'kh2'; length = 100 } }) }
        Mock -ModuleName DlScripts Get-TgConnection { @{} }
        Mock -ModuleName DlScripts Invoke-TgRpc { Get-DlFakeTgAnswer -Query $Query -File $global:TorrentBytes }
        # The Repo: every page is one game page, and its links are the two builds of a game.
        $repo = New-DlFakeHandler
        $repo.AddRoute('ajax\.php', (New-DlFakeResponse -Text ('<a href="https://dl.test/emu">Game (USA) (Vita3K).zip</a>' +
                    '<a href="https://dl.test/console">Game (USA) (NoNpDrm).zip</a>')))
        $repo.AddRoute('.', (New-DlFakeResponse -Text (Get-DlFixture -Area rom -Name 'game-page.html' -Raw)))
        $global:Repo = $repo
        Mock -ModuleName DlScripts New-DlHttpClientHandler { $global:Repo }
        $script:Http = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Http
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent @{ hash = 'x' }
        $script:Web = New-Option 'rgt' ([pscustomobject]@{ Url = 'https://repo/kh2-a'; Platform = 'ps2-iso'; Title = 'Kingdom Hearts II' })
        $script:Ps2 = New-Option 'ps2torrent' ([pscustomobject]@{ Path = 'KH2/Kingdom Hearts II (USA).iso'; Title = 'Kingdom Hearts II'; Index = 3; Length = 100 })
        $script:Tg = New-Option 'telegram' ([pscustomobject]@{ Title = 'Kingdom Hearts II'; DownloadCmd = '/download1'; SizeText = '1 GB' })
    }
    AfterEach {
        InModuleScope DlScripts { Reset-RgtSession }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'returns the first job and creates none for <Name>' -TestCases @(
        @{ Name = 'rgt'; Option = 'Web'; Kind = 'web' }
        @{ Name = 'ps2torrent'; Option = 'Ps2'; Kind = 'torrent' }
        @{ Name = 'telegram'; Option = 'Tg'; Kind = 'telegram' }
    ) {
        $option = Get-Variable -Name $Option -Scope Script -ValueOnly
        $first = Start-It -Option $option
        $first.state.kind | Should -Be $Kind
        (Start-It -Option $option).id | Should -Be $first.id
        (InModuleScope DlScripts { @(Get-DlJobList).Count }) | Should -Be 1
        # Started for the new job; joining a pending one starts nothing.
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
    }

    It 'starts its own job for the same title with another file path' {
        $first = Start-It -Option $script:Ps2
        $other = New-Option 'ps2torrent' ([pscustomobject]@{ Path = 'KH2/Kingdom Hearts II (Europe).iso'; Index = 4; Length = 100 })
        (Start-It -Option $other).id | Should -Not -Be $first.id
    }

    It 'starts its own job for another page or another bot command' {
        $first = Start-It -Option $script:Web
        (Start-It -Option (New-Option 'rgt' ([pscustomobject]@{ Url = 'https://repo/kh2-b'; Platform = 'ps2-iso'; Title = 'KH2' }))).id | Should -Not -Be $first.id
        $tg = Start-It -Option $script:Tg
        (Start-It -Option (New-Option 'telegram' ([pscustomobject]@{ Title = 'KH2'; DownloadCmd = '/download2'; SizeText = '1 GB' }))).id | Should -Not -Be $tg.id
    }

    It 'starts its own job for another Vita build and joins one that fits' {
        $page = [pscustomobject]@{ Url = 'https://repo/vita'; Platform = 'vita'; Title = 'Game' }
        $first = Start-It -Option (New-Option 'rgt' $page) -VitaBuild 'emu'
        (Start-It -Option (New-Option 'rgt' $page) -VitaBuild 'console').id | Should -Not -Be $first.id
        (Start-It -Option (New-Option 'rgt' $page) -VitaBuild 'emu').id | Should -Be $first.id
    }

    It 'starts a new job after the first one failed' {
        $first = Start-It -Option $script:Ps2
        InModuleScope DlScripts -Parameters @{ Id = $first.id } { Complete-DlJob -Job (Get-DlJobRecord -Id $Id) -Status failed -Message 'boom' }
        (Start-It -Option $script:Ps2).id | Should -Not -Be $first.id
    }
}

Describe 'A PS5 request and unfinished jobs' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'roms'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'matches a PS5 request only against PS5 jobs, and returns that job instead of starting another' {
        InModuleScope DlScripts -Parameters @{ Library = $script:Library } {
            $raw = [pscustomobject]@{ Title = 'Kingdom Hearts II'; DownloadCmd = '/download1' }
            $plan = [pscustomobject]@{ Folder = 'switch' }
            $local = [pscustomobject]@{ Root = $Library; To = ''; Plan = $plan }
            $console = [pscustomobject]@{ Root = 'PS5 switch'; To = 'ps5'; Plan = $plan }
            $tg = New-RomOption -Source telegram -Title $raw.Title -Raw $raw
            $ps5 = New-RomOption -Source ps5 -Title $raw.Title -Raw $raw
            $localJob = New-DlJob -Tool 'rom' -Title $raw.Title -Destination (Join-Path $Library 'switch') -Unit bytes -State @{ kind = 'telegram'; command = '/download1' }
            Find-RomOpenJob -Option $ps5 -Request $console | Should -BeNullOrEmpty
            $consoleJob = New-DlJob -Tool 'rom' -Title $raw.Title -Destination 'PS5 switch' -Unit bytes -State @{ kind = 'ps5'; command = '/download1' }
            (Start-RomOption -Option $ps5 -Request $console -Context @{}).id | Should -Be $consoleJob.id
            (Find-RomOpenJob -Option $tg -Request $local).id | Should -Be $localJob.id
            @(Get-DlJobList).Count | Should -Be 2
        }
    }
}
