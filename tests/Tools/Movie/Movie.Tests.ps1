# dl movie end to end: YTS and qBittorrent are the fake HTTP handler, fed the client tests' capture.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Movie {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'Batman' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlMovie @Arguments }
    }
    function script:Set-MovieConfig {
        param([hashtable]$Movie = @{})
        Set-DlTestConfig @{ movie = $Movie; qbittorrent = @{ url = 'http://qbit' }; destinations = @{ movie = $script:Library } }
        InModuleScope DlScripts { Resolve-DlDestination -Media movie } | Should -BeLike "$($script:Root)*"
    }
    # What qBittorrent was asked to add: one decoded request body per add.
    function script:Get-Added { @(Get-DlFakeQBittorrentChange -Handler $script:Http | Where-Object { $_ -like 'add *' } | ForEach-Object { [System.Net.WebUtility]::UrlDecode($_) }) }
    function script:Get-Log { [System.IO.File]::ReadAllText($script:Log) }
}

Describe 'Invoke-DlMovie' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Movies'
        $script:Log = Join-Path $script:Root 'movie.log'
        InModuleScope DlScripts -Parameters @{ Log = $script:Log } { Set-DlLogOption -Quiet:$true -FilePath $Log }
        Set-MovieConfig
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('query_term=zzzqqq', (New-DlFakeResponse -Text (Get-DlFixture -Area yts -Name 'search-empty.json' -Raw)))
        $script:Http.AddRoute('^GET https://yts\.(bz|example)/api/v2/list_movies\.json', (New-DlFakeResponse -Text (Get-DlFixture -Area yts -Name 'search-batman.json' -Raw)))
        Add-DlFakeQBittorrent -Handler $script:Http
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is registered, takes the query from position 0, documents every parameter and has its config defaults' {
        (InModuleScope DlScripts { Get-DlCommand -Name 'movie' }).Function | Should -Be 'Invoke-DlMovie'
        $parameter = InModuleScope DlScripts { (Get-Command Invoke-DlMovie).Parameters['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $parameter.Position | Should -Be 0
        $parameter.ValueFromRemainingArguments | Should -BeTrue
        $help = InModuleScope DlScripts { Get-Help Invoke-DlMovie -Full }
        foreach ($name in 'Query', 'Quality', 'List', 'Pick', 'Dest') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
        $validValues = InModuleScope DlScripts { (Get-Command Invoke-DlMovie).Parameters['Quality'].Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } | ForEach-Object { $_.ValidValues } }
        @($validValues) | Should -Be @('720p', '1080p', '2160p', '4k', '3D')
        $config = InModuleScope DlScripts { Get-DlConfig -Section 'movie' }
        $config.quality | Should -Be '1080p'
        $config.maxResults | Should -Be 15
        $config.ytsBaseUrl | Should -Be 'https://yts.bz'
    }

    It 'queues the best candidate into the library root and leaves the folder to the torrent' {
        $result = Invoke-Movie
        $result.status | Should -Be 'queued'
        $result.title | Should -Be 'Batman: Knightfall, Part 1 (2026) 1080p web'
        $result.destination | Should -Be $script:Library
        $result.seeds | Should -Be 100
        $result.size | Should -Not -BeNullOrEmpty
        $added = @(Get-Added)
        $added.Count | Should -Be 1
        $added[0] | Should -BeLike '*magnet:?xt=urn:btih:*'
        $added[0] | Should -BeLike "*savepath=$($script:Library)*"
        ([string]$script:Http.GetRequests()[0].Uri) | Should -BeLike 'https://yts.bz/*query_term=Batman*'
    }

    It 'searches the site at movie.ytsBaseUrl' {
        Set-MovieConfig @{ ytsBaseUrl = 'https://yts.example' }
        Invoke-Movie | Out-Null
        ([string]$script:Http.GetRequests()[0].Uri) | Should -BeLike 'https://yts.example/*'
    }

    It 'prefers --quality, with 4k meaning 2160p, over movie.quality' {
        (Invoke-Movie @{ Quality = '4k' }).title | Should -Be 'Batman: Knightfall, Part 1 (2026) 2160p BluRay'
        Set-MovieConfig @{ quality = '720p' }
        (Invoke-Movie @{ Pick = 2 }).title | Should -Be 'Heart of Batman (2018) 720p BluRay'
    }

    It 'lists the movies numbered with the default marked and queues nothing' {
        $result = Invoke-Movie @{ List = $true }
        $result.status | Should -Be 'listed'
        $result.destination | Should -Be $script:Library
        @($result.items).Count | Should -Be 4
        $result.items[0].index | Should -Be 1
        $result.items[0].picked | Should -BeTrue
        $result.items[0].label | Should -BeLike '[[]1] Batman: Knightfall, Part 1 (2026) | 1080p web | * | 100 seeds <- chosen without --pick'
        $result.items[1].picked | Should -BeFalse
        $result.items[1].quality | Should -Be '1080p'
        $result.items[1].type | Should -Be 'bluray'
        $result.message | Should -BeLike '*--pick <n>*'
        Get-Added | Should -BeNullOrEmpty
    }

    It 'flags a title that does not match, with imdb and plot, warns and still queues' {
        $listed = Invoke-Movie @{ Query = 'Avengers Doomsday 2026'; List = $true }
        $listed.items[0].titleMatch | Should -BeFalse
        $listed.items[0].imdb | Should -Be 'tt32333324'
        $listed.items[0].plot | Should -BeLike 'When the mysterious behemoth k*'
        Get-Log | Should -BeLike '*WARN*YTS has no title matching "Avengers Doomsday 2026". Batman: Knightfall, Part 1 (2026) may be a different film: When the mysterious*(https://www.imdb.com/title/tt32333324/)*'
        Get-Added | Should -BeNullOrEmpty
        $result = Invoke-Movie @{ Query = 'Avengers Doomsday 2026' }
        $result.status | Should -Be 'queued'
        $result.titleMatch | Should -BeFalse
        $result.imdb | Should -Be 'tt32333324'
        $result.plot | Should -BeLike 'When the mysterious behemoth k*'
        @([regex]::Matches((Get-Log), 'no title matching')).Count | Should -Be 2
    }

    It 'marks a matching title and does not warn' {
        $listed = Invoke-Movie @{ List = $true }
        $listed.items[0].titleMatch | Should -BeTrue
        $listed.items[0].imdb | Should -Be 'tt32333324'
        (Invoke-Movie).titleMatch | Should -BeTrue
        Get-Log | Should -Not -BeLike '*no title matching*'
    }

    It '--pick n queues candidate n from the same numbering' {
        $listed = Invoke-Movie @{ List = $true }
        (Invoke-Movie @{ Pick = 3 }).title | Should -BeLike "$($listed.items[2].title)*"
    }

    It 'rejects a --pick outside the list, naming the range' {
        { Invoke-Movie @{ Pick = 0 } } | Should -Throw '*--pick must be between 1 and 4*'
        { Invoke-Movie @{ Pick = 5 } } | Should -Throw '*--pick must be between 1 and 4*'
        Get-Added | Should -BeNullOrEmpty
    }

    It 'honours movie.maxResults' {
        Set-MovieConfig @{ maxResults = 2 }
        @((Invoke-Movie @{ List = $true }).items).Count | Should -Be 2
    }

    It 'is notFound when YTS has no movie' {
        (Invoke-Movie @{ Query = 'zzzqqq' }).status | Should -Be 'notFound'
        Get-Added | Should -BeNullOrEmpty
    }
}
