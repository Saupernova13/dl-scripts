# dl game end to end: appnetica.com and qBittorrent are the fake HTTP handler, the login is stored under the test root.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Game {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'Hades' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlGame @Arguments }
    }
    function script:Set-GameConfig {
        param([hashtable]$Game = @{})
        Set-DlTestConfig @{ game = $Game; qbittorrent = @{ url = 'http://qbit' }; destinations = @{ game_pc = $script:Library } }
        InModuleScope DlScripts { Resolve-DlDestination -Media game_pc } | Should -BeLike "$($script:Root)*"
    }
    # A fresh site: -Game as "Title|slug|type" per search result; -Page is the game page; -Refuse makes qBittorrent reject the upload.
    function script:Set-Site {
        param(
            [string[]]$Game = @('Hades II|hades-ii-steam|steam_folder', 'Hades|hades-gog|gog', 'Hades|hades-steam|steam_rip'),
            [string]$Page = (Get-DlFixture -Area appnetica -Name 'game-hades-ii.html' -Raw),
            [switch]$Refuse
        )
        $items = @($Game | ForEach-Object {
                $title, $slug, $type = $_ -split '\|'
                @{ title = $title; slug = $slug; expand = @{ publication_type = @{ source = $type } } }
            })
        $search = @{ nodes = @(@{ type = 'data'; uses = @{ search_params = @('term') }; data = @(, @{ games = @{ items = $items } }) }) } | ConvertTo-Json -Depth 10 -Compress
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('^GET https://appnetica\.com/search/', (New-DlFakeResponse -Text $search))
        $script:Http.AddRoute('^POST https://appnetica\.com/auth\?/login', (New-DlFakeResponse -Text '{"type":"success"}'))
        $script:Http.AddRoute('^GET https://appnetica\.com/games/', (New-DlFakeResponse -Text $Page))
        $script:Http.AddRoute('^GET https://appnetica\.com/file/', (New-DlFakeResponse -Bytes ([System.Text.Encoding]::ASCII.GetBytes('d8:announce'))))
        if ($Refuse) { $script:Http.AddRoute('^POST http://qbit/api/v2/torrents/add', (New-DlFakeResponse -Status 415 -Text 'Torrent file is not valid')) }
        Add-DlFakeQBittorrent -Handler $script:Http
    }
    function script:Get-Asked { param([string]$Match) @($script:Http.GetRequests() | Where-Object { ([string]$_.Uri) -match $Match }) }
    function script:Get-Added { @(Get-DlFakeQBittorrentChange -Handler $script:Http | Where-Object { $_ -like 'add *' }) }
}

Describe 'Invoke-DlGame' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Games'
        InModuleScope DlScripts {
            Set-DlLogOption -Quiet:$true
            Set-DlCredential -Name appnetica -UserName 'me@example.test' -Secret (ConvertTo-SecureString -String 'pw' -AsPlainText -Force) | Out-Null
        }
        Set-GameConfig
        Mock -ModuleName DlScripts Get-DlHomeDir { Join-Path $script:Root 'home' }
        # The login and search sessions are private, so they take their handler from here. The fake reads no
        # Set-Cookie header, so the pb_auth cookie goes into the jar directly.
        Mock -ModuleName DlScripts New-DlHttpClientHandler {
            $CookieContainer.Add([System.Net.Cookie]::new('pb_auth', 'token', '/', 'appnetica.com'))
            $script:Http
        }
        Set-Site
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is registered, takes the query from position 0, documents every parameter and has its config defaults' {
        (InModuleScope DlScripts { Get-DlCommand -Name 'game' }).Function | Should -Be 'Invoke-DlGame'
        $parameter = InModuleScope DlScripts { (Get-Command Invoke-DlGame).Parameters['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $parameter.Position | Should -Be 0
        $parameter.ValueFromRemainingArguments | Should -BeTrue
        $help = InModuleScope DlScripts { Get-Help Invoke-DlGame -Full }
        foreach ($name in 'Query', 'List', 'Pick', 'Dest') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
        $config = InModuleScope DlScripts { Get-DlConfig -Section 'game' }
        $config.maxResults | Should -Be 10
        $config.baseUrl | Should -Be 'https://appnetica.com'
    }

    It 'logs in and queues the first Steam version: the torrent file goes to qBittorrent, saving into the library root' {
        $result = Invoke-Game
        $result.status | Should -Be 'queued'
        $result.title | Should -Be 'Hades II'
        $result.destination | Should -Be $script:Library
        ([string](Get-Asked '/search/')[0].Uri) | Should -BeLike '*term=Hades&*'
        $body = @(Get-Asked '/auth\?/login')[0].Body
        $body | Should -Match 'email=me%40example.test'
        $body | Should -Match 'password=pw'
        @(Get-Asked '/games/hades-ii-steam$').Count | Should -Be 1
        @(Get-Asked '/file/02ktefgfmih2czj\?game=d9edlr9qx2x17fx').Count | Should -Be 1
        $added = @(Get-Added)
        $added.Count | Should -Be 1
        $added[0] | Should -BeLike '*hades-ii-steam.torrent*'
        $added[0] | Should -BeLike '*d8:announce*'
        $added[0] | Should -BeLike "*$($script:Library)*"
    }

    It 'lists the Steam versions numbered with the default marked, needing no login and queueing nothing' {
        $result = Invoke-Game @{ List = $true }
        $result.status | Should -Be 'listed'
        $result.destination | Should -Be $script:Library
        @($result.items).Count | Should -Be 2
        $result.items[0].index | Should -Be 1
        $result.items[0].picked | Should -BeTrue
        $result.items[0].label | Should -BeLike '[[]1] Hades II | steam_folder | https://appnetica.com/games/hades-ii-steam <- chosen without --pick'
        $result.items[1].type | Should -Be 'steam_rip'
        $result.items[1].picked | Should -BeFalse
        $result.message | Should -BeLike '*dl game "Hades" --pick <n>'
        @(Get-Asked '/auth|/games/|/file/|qbit').Count | Should -Be 0
    }

    It '--pick n takes game n from the same numbering' {
        (Invoke-Game @{ Pick = 2 }).title | Should -Be 'Hades'
        @(Get-Asked '/games/hades-steam$').Count | Should -Be 1
    }

    It 'rejects a --pick outside the list, naming the range' {
        { Invoke-Game @{ Pick = 0 } } | Should -Throw '*--pick must be between 1 and 2*'
        { Invoke-Game @{ Pick = 3 } } | Should -Throw '*--pick must be between 1 and 2*'
        Get-Added | Should -BeNullOrEmpty
    }

    It 'honours game.maxResults' {
        Set-GameConfig @{ maxResults = 1 }
        @((Invoke-Game @{ List = $true }).items).Count | Should -Be 1
    }

    It 'is notFound when appnetica has nothing, or only repacks and other stores' {
        Set-Site -Game @()
        (Invoke-Game).message | Should -BeLike '*no results*'
        Set-Site -Game @('X|x-dec|dec', 'X|x|gog')
        $result = Invoke-Game
        $result.status | Should -Be 'notFound'
        $result.message | Should -BeLike '*only repacks or other stores*'
        Get-Added | Should -BeNullOrEmpty
    }

    It 'fails clearly when the game page has no download link' {
        Set-Site -Page '<html>403 unavailable</html>'
        { Invoke-Game } | Should -Throw '*No download link on https://appnetica.com/games/hades-ii-steam*'
        Get-Added | Should -BeNullOrEmpty
    }

    It 'keeps a copy of the torrent in Downloads when qBittorrent refuses it' {
        Set-Site -Refuse
        { Invoke-Game } | Should -Throw
        $copy = Join-Path (Join-Path (Join-Path $script:Root 'home') 'Downloads') 'hades-ii-steam.torrent'
        [System.IO.File]::ReadAllText($copy) | Should -Be 'd8:announce'
    }

    It 'leaves Downloads alone when the upload works' {
        Invoke-Game | Out-Null
        Test-Path -LiteralPath (Join-Path (Join-Path $script:Root 'home') 'Downloads') | Should -BeFalse
    }
}
