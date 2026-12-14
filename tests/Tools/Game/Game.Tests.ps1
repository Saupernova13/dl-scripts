BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Game {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'Hades' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlGame @Arguments }
    }
    function script:New-Game {
        param([string]$Title, [string]$Slug, [string]$Type)
        [pscustomobject]@{ Title = $Title; Slug = $Slug; Url = "https://appnetica.com/games/$Slug"; PublicationType = $Type }
    }
}

Describe 'Invoke-DlGame' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Games'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        Mock -ModuleName DlScripts Get-DlHomeDir { Join-Path $script:Root 'home' }
        $script:Found = @((New-Game 'Hades II' 'hades-ii-steam' 'steam_folder'), (New-Game 'Hades' 'hades-gog' 'gog'), (New-Game 'Hades' 'hades-steam' 'steam_rip'))
        $script:Calls = @{ Search = $null; Connect = $null; Link = $null; Torrent = $null }
        Mock -ModuleName DlScripts Search-Appnetica { $script:Calls.Search = @{ Query = $Query; BaseUrl = $BaseUrl }; $script:Found }
        Mock -ModuleName DlScripts Get-DlCredential { [pscustomobject]@{ Name = 'appnetica'; UserName = 'me@example.test'; Secret = (ConvertTo-SecureString -String 'pw' -AsPlainText -Force) } }
        Mock -ModuleName DlScripts Connect-Appnetica { $script:Calls.Connect = @{ Email = $Email; Password = $Password }; 'session' }
        $script:LinkResult = 'https://appnetica.com/file/aa?game=bb'
        Mock -ModuleName DlScripts Get-AppneticaDownloadUrl { $script:Calls.Link = $GameUrl; $script:LinkResult }
        Mock -ModuleName DlScripts Get-AppneticaTorrent { $script:Calls.Torrent = $Url; , ([byte[]](1, 2, 3)) }
        $script:Started = $null
        $script:AddFails = $false
        Mock -ModuleName DlScripts Add-DlTorrent {
            if ($script:AddFails) { throw 'qBittorrent said no' }
            $script:Started = @{ Tool = $Tool; Title = $Title; Bytes = $TorrentBytes; Name = $TorrentName; SavePath = $SavePath; Data = $Data }
            [pscustomobject]@{ tool = $Tool; status = 'queued'; title = $Title; destination = $SavePath }
        }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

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

    It 'queues the first Steam version: the torrent file goes to qBittorrent, saving into the library root' {
        $result = Invoke-Game
        $result.status | Should -Be 'queued'
        $result.title | Should -Be 'Hades II'
        $script:Started.Tool | Should -Be 'game'
        $script:Started.SavePath | Should -Be $script:Library
        $script:Started.Name | Should -Be 'hades-ii-steam.torrent'
        $script:Started.Bytes | Should -Be @(1, 2, 3)
        $script:Calls.Search.Query | Should -Be 'Hades'
        $script:Calls.Search.BaseUrl | Should -Be 'https://appnetica.com'
        $script:Calls.Link | Should -Be 'https://appnetica.com/games/hades-ii-steam'
        $script:Calls.Torrent | Should -Be 'https://appnetica.com/file/aa?game=bb'
        $script:Calls.Connect.Email | Should -Be 'me@example.test'
        $script:Calls.Connect.Password | Should -Be 'pw'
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
        $script:Started | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DlScripts Connect-Appnetica -Times 0 -Exactly
        Should -Invoke -ModuleName DlScripts Get-DlCredential -Times 0 -Exactly
    }

    It '--pick n takes game n from the same numbering' {
        Invoke-Game @{ Pick = 2 } | Out-Null
        $script:Calls.Link | Should -Be 'https://appnetica.com/games/hades-steam'
        $script:Started.Title | Should -Be 'Hades'
    }

    It 'rejects a --pick outside the list, naming the range' {
        { Invoke-Game @{ Pick = 0 } } | Should -Throw '*--pick must be between 1 and 2*'
        { Invoke-Game @{ Pick = 3 } } | Should -Throw '*--pick must be between 1 and 2*'
        $script:Started | Should -BeNullOrEmpty
    }

    It 'honours game.maxResults' {
        InModuleScope DlScripts { Write-DlTextFile -Path (Get-DlConfigPath) -Content '{"game":{"maxResults":1}}'; Clear-DlConfigCache }
        @((Invoke-Game @{ List = $true }).items).Count | Should -Be 1
    }

    It 'is notFound when appnetica has nothing, or only repacks and other stores' {
        $script:Found = @()
        (Invoke-Game).message | Should -BeLike '*no results*'
        $script:Found = @((New-Game 'X' 'x-dec' 'dec'), (New-Game 'X' 'x' 'gog'))
        $result = Invoke-Game
        $result.status | Should -Be 'notFound'
        $result.message | Should -BeLike '*only repacks or other stores*'
        $script:Started | Should -BeNullOrEmpty
    }

    It 'fails clearly when the game page has no download link' {
        $script:LinkResult = $null
        { Invoke-Game } | Should -Throw '*No download link on https://appnetica.com/games/hades-ii-steam*'
        $script:Started | Should -BeNullOrEmpty
    }

    It 'keeps a copy of the torrent in Downloads when qBittorrent refuses it' {
        $script:AddFails = $true
        { Invoke-Game } | Should -Throw '*qBittorrent said no*'
        $copy = Join-Path (Join-Path (Join-Path $script:Root 'home') 'Downloads') 'hades-ii-steam.torrent'
        [System.IO.File]::ReadAllBytes($copy) | Should -Be @(1, 2, 3)
    }

    It 'leaves Downloads alone when the upload works' {
        Invoke-Game | Out-Null
        Test-Path -LiteralPath (Join-Path (Join-Path $script:Root 'home') 'Downloads') | Should -BeFalse
    }
}
