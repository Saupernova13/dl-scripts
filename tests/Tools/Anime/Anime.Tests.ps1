BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Anime {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'Frieren' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlAnime @Arguments }
    }
    function script:Set-AnimeConfig {
        param([string]$Json)
        InModuleScope DlScripts -Parameters @{ Json = $Json } { Write-DlTextFile -Path (Get-DlConfigPath) -Content $Json; Clear-DlConfigCache }
    }
    $script:Fixture = @(InModuleScope DlScripts -Parameters @{ Html = (Get-DlFixture -Area nyaa -Name 'search-frieren.html' -Raw) } { ConvertFrom-NyaaSearchHtml -Html $Html })
}

Describe 'Invoke-DlAnime' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Anime'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $script:Rows = $script:Fixture
        $script:Searches = @()
        $script:Plain = @()
        Mock -ModuleName DlScripts Search-Nyaa {
            $script:Searches += @{ Query = $Query; Category = $Category; Filter = $Filter }
            if ($Query -like '*dual audio') { $script:Rows } else { $script:Plain }
        }
        $script:Started = $null
        Mock -ModuleName DlScripts Add-DlTorrent {
            $script:Started = @{ Tool = $Tool; Title = $Title; Uri = $Uri; SavePath = $SavePath; ContentLayout = $ContentLayout; Data = $Data }
            [pscustomobject]@{ tool = $Tool; status = 'queued'; title = $Title; destination = $SavePath }
        }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is registered, takes the query from position 0, documents every parameter and has its config defaults' {
        (InModuleScope DlScripts { Get-DlCommand -Name 'anime' }).Function | Should -Be 'Invoke-DlAnime'
        $positions = InModuleScope DlScripts { $p = (Get-Command Invoke-DlAnime).Parameters; $p['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $positions.Position | Should -Be 0
        $positions.ValueFromRemainingArguments | Should -BeTrue
        $help = InModuleScope DlScripts { Get-Help Invoke-DlAnime -Full }
        foreach ($name in 'Query', 'Movie', 'Filter', 'TrustedOnly', 'List', 'Pick', 'Dest') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
        $config = InModuleScope DlScripts { Get-DlConfig -Section 'anime' }
        $config.maxResults | Should -Be 75
        $config.autoAppendDualAudio | Should -BeTrue
        @($config.preferredUploaders) | Should -Be @('judas', 'cerebrus', 'cleo', 'animetime')
    }

    Context 'searching' {
        It 'adds dual audio to the query and searches every category' {
            Invoke-Anime | Out-Null
            $script:Searches.Count | Should -Be 1
            $script:Searches[0].Query | Should -Be 'Frieren dual audio'
            $script:Searches[0].Category | Should -Be '0_0'
            $script:Searches[0].Filter | Should -Be 0
        }

        It 'searches the plain query when the dual audio search has no dual audio results' {
            $script:Plain = @($script:Fixture | Where-Object { $_.Title -like '*Rapta' })
            $script:Rows = @([pscustomobject]@{ Title = 'Frieren 1080p'; Magnet = 'magnet:?xt=urn:btih:a'; Size = '1 GiB'; Seeders = 1 })
            $result = Invoke-Anime @{ List = $true }
            @($script:Searches.Query) | Should -Be @('Frieren dual audio', 'Frieren')
            @($result.items).Count | Should -Be 1
            $result.items[0].title | Should -BeLike '*Rapta'
        }

        It 'keeps the dual audio search when the plain one is empty too' {
            $script:Rows = @([pscustomobject]@{ Title = 'Frieren 1080p'; Magnet = 'magnet:?xt=urn:btih:a'; Size = '1 GiB'; Seeders = 1 })
            @((Invoke-Anime @{ List = $true }).items).Count | Should -Be 1
        }

        It 'does not add dual audio when the query has it, the config turns it off, or a filter is given' {
            Invoke-Anime @{ Query = 'Frieren Dual-Audio' } | Out-Null
            $script:Searches[-1].Query | Should -Be 'Frieren Dual-Audio'
            Invoke-Anime @{ Filter = '1080p' } | Out-Null
            $script:Searches[-1].Query | Should -Be 'Frieren 1080p'
            Set-AnimeConfig '{"anime":{"autoAppendDualAudio":false}}'
            Invoke-Anime | Out-Null
            $script:Searches[-1].Query | Should -Be 'Frieren'
        }

        It 'asks nyaa for trusted uploaders only on request' {
            Invoke-Anime @{ TrustedOnly = $true } | Out-Null
            $script:Searches[0].Filter | Should -Be 2
        }
    }

    Context 'queueing' {
        It 'queues the best series torrent into <root>\<Show> without a folder of its own' {
            $result = Invoke-Anime
            $result.status | Should -Be 'queued'
            $result.title | Should -BeLike '[[]Judas] Sousou no Frieren*Season 02*'
            $script:Started.Tool | Should -Be 'anime'
            $script:Started.SavePath | Should -Be (Join-Path $script:Library 'Sousou no Frieren')
            $script:Started.ContentLayout | Should -Be 'NoSubfolder'
            $script:Started.Uri | Should -BeLike 'magnet:?xt=urn:btih:*'
            $script:Started.Data.uploader | Should -Be 'Judas'
            $script:Started.Data.seeders | Should -Be 354
            $script:Started.Data.kind | Should -Be 'batch'
        }

        It 'queues a movie loose into the movie root, leaving the layout alone' {
            Invoke-Anime @{ Query = 'Your Name'; Movie = $true } | Out-Null
            $script:Started.SavePath | Should -Be $script:Library
            $script:Started.ContentLayout | Should -BeNullOrEmpty
        }

        It 'honours anime.preferredUploaders' {
            Set-AnimeConfig '{"anime":{"preferredUploaders":["tenrai"]}}'
            Invoke-Anime | Out-Null
            $script:Started.Title | Should -BeLike '[[]Tenrai-Sensei]*' -Because 'its 200 point bonus lifts it over Judas, which is no longer preferred'
            $listed = Invoke-Anime @{ List = $true }
            ($listed.items | Where-Object { $_.uploader -eq 'Judas' } | Select-Object -First 1).tags | Should -Not -Contain 'PREFERRED'
        }

        It 'is notFound when nyaa has nothing' {
            $script:Rows = @()
            $result = Invoke-Anime @{ Query = 'zzzqqq' }
            $result.status | Should -Be 'notFound'
            $script:Started | Should -BeNullOrEmpty
        }
    }

    Context 'listing and picking' {
        It 'lists the torrents numbered, tagged and with the default marked, and queues nothing' {
            $result = Invoke-Anime @{ List = $true }
            $result.status | Should -Be 'listed'
            $result.destination | Should -Be $script:Library
            @($result.items).Count | Should -Be 12
            $result.items[0].index | Should -Be 1
            $result.items[0].picked | Should -BeTrue
            $result.items[0].label | Should -BeLike '*<- chosen without --pick'
            $result.items[0].tags | Should -Be @('BATCH/SEASON', 'PREFERRED', 'DUAL AUDIO')
            $result.items[0].path | Should -Be (Join-Path $script:Library 'Sousou no Frieren')
            $result.items[1].picked | Should -BeFalse
            $result.message | Should -BeLike '*dl anime "Frieren" --pick <n>'
            (Invoke-Anime @{ List = $true; Movie = $true }).message | Should -BeLike '*dl anime "Frieren" --movie --pick <n>'
            $script:Started | Should -BeNullOrEmpty
        }

        It 'honours anime.maxResults' {
            Set-AnimeConfig '{"anime":{"maxResults":3}}'
            @((Invoke-Anime @{ List = $true }).items).Count | Should -Be 3
        }

        It '--pick n queues candidate n from the same numbering' {
            $listed = Invoke-Anime @{ List = $true }
            Invoke-Anime @{ Pick = 3 } | Out-Null
            $script:Started.Title | Should -Be $listed.items[2].title
        }

        It 'rejects a --pick outside the list, naming the range' {
            { Invoke-Anime @{ Pick = 0 } } | Should -Throw '*--pick must be between 1 and 12*'
            { Invoke-Anime @{ Pick = 13 } } | Should -Throw '*--pick must be between 1 and 12*'
            $script:Started | Should -BeNullOrEmpty
        }
    }
}
