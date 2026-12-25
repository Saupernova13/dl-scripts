BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Movie {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'Batman' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlMovie @Arguments }
    }
    $script:Fixture = @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area yts -Name 'search-batman.json' -Raw) } { ConvertFrom-YtsJson -Json $Json })
}

Describe 'Invoke-DlMovie' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Movies'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $script:Movies = $script:Fixture
        $script:Asked = @{ Query = $null; BaseUrl = $null }
        Mock -ModuleName DlScripts Search-Yts { $script:Asked.Query = $Query; $script:Asked.BaseUrl = $BaseUrl; $script:Movies }
        $script:Started = $null
        Mock -ModuleName DlScripts Add-DlTorrent {
            $script:Started = @{ Tool = $Tool; Title = $Title; Uri = $Uri; SavePath = $SavePath; Data = $Data }
            [pscustomobject]@{ tool = $Tool; status = 'queued'; title = $Title; destination = $SavePath }
        }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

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
        $script:Started.Tool | Should -Be 'movie'
        $script:Started.SavePath | Should -Be $script:Library
        $script:Started.Uri | Should -BeLike 'magnet:?xt=urn:btih:*'
        $script:Started.Data.seeds | Should -Be 100
        $script:Started.Data.size | Should -Not -BeNullOrEmpty
        $script:Asked.Query | Should -Be 'Batman'
        $script:Asked.BaseUrl | Should -Be 'https://yts.bz'
    }

    It 'passes movie.ytsBaseUrl to the client' {
        InModuleScope DlScripts { Write-DlTextFile -Path (Get-DlConfigPath) -Content '{"movie":{"ytsBaseUrl":"https://yts.example"}}'; Clear-DlConfigCache }
        Invoke-Movie | Out-Null
        $script:Asked.BaseUrl | Should -Be 'https://yts.example'
    }

    It 'prefers --quality, with 4k meaning 2160p, over movie.quality' {
        Invoke-Movie @{ Quality = '4k' } | Out-Null
        $script:Started.Title | Should -Be 'Batman: Knightfall, Part 1 (2026) 2160p BluRay'
        InModuleScope DlScripts { Write-DlTextFile -Path (Get-DlConfigPath) -Content '{"movie":{"quality":"720p"}}'; Clear-DlConfigCache }
        Invoke-Movie @{ Pick = 2 } | Out-Null
        $script:Started.Title | Should -Be 'Heart of Batman (2018) 720p BluRay'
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
        $script:Started | Should -BeNullOrEmpty
    }

    It 'flags a title that does not match, with imdb and plot, warns and still queues' {
        $listed = Invoke-Movie @{ Query = 'Avengers Doomsday 2026'; List = $true }
        $listed.items[0].titleMatch | Should -BeFalse
        $listed.items[0].imdb | Should -Be 'tt32333324'
        $listed.items[0].plot | Should -BeLike 'When the mysterious behemoth k*'
        Should -Invoke -ModuleName DlScripts Write-DlLog -Times 1 -ParameterFilter { $Level -eq 'WARN' -and $Message -like 'YTS has no title matching "Avengers Doomsday 2026". Batman: Knightfall, Part 1 (2026) may be a different film: When the mysterious*(https://www.imdb.com/title/tt32333324/)' }
        $script:Started | Should -BeNullOrEmpty
        $result = Invoke-Movie @{ Query = 'Avengers Doomsday 2026' }
        $result.status | Should -Be 'queued'
        $script:Started.Data.titleMatch | Should -BeFalse
        $script:Started.Data.imdb | Should -Be 'tt32333324'
        $script:Started.Data.plot | Should -BeLike 'When the mysterious behemoth k*'
        Should -Invoke -ModuleName DlScripts Write-DlLog -Times 2 -ParameterFilter { $Level -eq 'WARN' -and $Message -like '*no title matching*' }
    }

    It 'marks a matching title and does not warn' {
        $listed = Invoke-Movie @{ List = $true }
        $listed.items[0].titleMatch | Should -BeTrue
        $listed.items[0].imdb | Should -Be 'tt32333324'
        Invoke-Movie | Out-Null
        $script:Started.Data.titleMatch | Should -BeTrue
        Should -Invoke -ModuleName DlScripts Write-DlLog -Times 0 -ParameterFilter { $Level -eq 'WARN' -and $Message -like '*no title matching*' }
    }

    It '--pick n queues candidate n from the same numbering' {
        $listed = Invoke-Movie @{ List = $true }
        Invoke-Movie @{ Pick = 3 } | Out-Null
        $script:Started.Title | Should -BeLike "$($listed.items[2].title)*"
    }

    It 'rejects a --pick outside the list, naming the range' {
        { Invoke-Movie @{ Pick = 0 } } | Should -Throw '*--pick must be between 1 and 4*'
        { Invoke-Movie @{ Pick = 5 } } | Should -Throw '*--pick must be between 1 and 4*'
        $script:Started | Should -BeNullOrEmpty
    }

    It 'honours movie.maxResults' {
        InModuleScope DlScripts { Write-DlTextFile -Path (Get-DlConfigPath) -Content '{"movie":{"maxResults":2}}'; Clear-DlConfigCache }
        @((Invoke-Movie @{ List = $true }).items).Count | Should -Be 2
    }

    It 'is notFound when YTS has no movie' {
        $script:Movies = @()
        $result = Invoke-Movie @{ Query = 'zzzqqq' }
        $result.status | Should -Be 'notFound'
        $script:Started | Should -BeNullOrEmpty
    }
}
