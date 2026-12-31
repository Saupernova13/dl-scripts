# dl anime end to end: nyaa.si and qBittorrent are the fake HTTP handler, fed the client tests' capture.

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
        param([hashtable]$Anime = @{})
        Set-DlTestConfig @{ anime = $Anime; qbittorrent = @{ url = 'http://qbit' }; destinations = @{ anime_series = $script:Library; anime_movie = $script:Library } }
        InModuleScope DlScripts { Resolve-DlDestination -Media anime_series; Resolve-DlDestination -Media anime_movie } | ForEach-Object { $_ | Should -BeLike "$($script:Root)*" }
    }
    # A nyaa.si results table, as the capture lays one out.
    function script:New-NyaaPage {
        param([string[]]$Title)
        $rows = foreach ($name in $Title) {
            "<tr class=`"default`"><td><a href=`"/view/1`" title=`"$name`">$name</a></td><td class=`"text-center`"><a href=`"magnet:?n=1`">m</a></td>" +
            "<td class=`"text-center`">1 GiB</td><td class=`"text-center`">2026-01-01</td><td class=`"text-center`">1</td><td class=`"text-center`">0</td><td class=`"text-center`">0</td></tr>"
        }
        return "<table>$($rows -join '')</table>"
    }
    # A fresh site: the dual audio search answers -Dual, every other search -Plain.
    function script:Set-Site {
        param([string]$Dual = $script:Capture, [string]$Plain = $script:Capture)
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('^GET https://nyaa\.si/\?.*q=[^&]*dual%20audio&', (New-DlFakeResponse -Text $Dual))
        $script:Http.AddRoute('^GET https://nyaa\.si/\?', (New-DlFakeResponse -Text $Plain))
        Add-DlFakeQBittorrent -Handler $script:Http
    }
    # The nyaa searches made, as sent (the recorded address is unescaped).
    function script:Get-Searched { @($script:Http.GetRequests() | ForEach-Object { [string]$_.Uri } | Where-Object { $_ -like 'https://nyaa.si/*' }) }
    function script:Get-Query { @(Get-Searched | ForEach-Object { [regex]::Match($_, 'q=([^&]*)').Groups[1].Value }) }
    # What qBittorrent was asked to add: one decoded request body per add.
    function script:Get-Added { @(Get-DlFakeQBittorrentChange -Handler $script:Http | Where-Object { $_ -like 'add *' } | ForEach-Object { [System.Net.WebUtility]::UrlDecode($_) }) }
    $script:Capture = Get-DlFixture -Area nyaa -Name 'search-frieren.html' -Raw
}

Describe 'Invoke-DlAnime' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Anime'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-AnimeConfig
        Set-Site
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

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
            @(Get-Searched).Count | Should -Be 1
            @(Get-Searched)[0] | Should -BeLike '*[?]f=0&c=0_0&q=Frieren dual audio&*'
        }

        It 'searches the plain query when the dual audio search has no dual audio results' {
            Set-Site -Dual (New-NyaaPage 'Frieren 1080p') -Plain (New-NyaaPage 'Frieren Dual Audio Rapta')
            $result = Invoke-Anime @{ List = $true }
            @(Get-Query) | Should -Be @('Frieren dual audio', 'Frieren')
            @($result.items).Count | Should -Be 1
            $result.items[0].title | Should -BeLike '*Rapta'
        }

        It 'keeps the dual audio search when the plain one is empty too' {
            Set-Site -Dual (New-NyaaPage 'Frieren 1080p') -Plain ''
            $result = Invoke-Anime @{ List = $true }
            @($result.items).title | Should -Be 'Frieren 1080p'
        }

        It 'does not add dual audio when the query has it, the config turns it off, or a filter is given' {
            Invoke-Anime @{ Query = 'Frieren Dual-Audio'; List = $true } | Out-Null
            @(Get-Query)[-1] | Should -Be 'Frieren Dual-Audio'
            Invoke-Anime @{ Filter = '1080p'; List = $true } | Out-Null
            @(Get-Query)[-1] | Should -Be 'Frieren 1080p'
            Set-AnimeConfig @{ autoAppendDualAudio = $false }
            Invoke-Anime @{ List = $true } | Out-Null
            @(Get-Query)[-1] | Should -Be 'Frieren'
        }

        It 'asks nyaa for trusted uploaders only on request' {
            Invoke-Anime @{ TrustedOnly = $true; List = $true } | Out-Null
            @(Get-Searched)[0] | Should -BeLike '*[?]f=2&*'
        }
    }

    Context 'queueing' {
        It 'queues the best series torrent into <root>\<Show> without a folder of its own' {
            $result = Invoke-Anime
            $result.status | Should -Be 'queued'
            $result.title | Should -BeLike '[[]Judas] Sousou no Frieren*Season 02*'
            $show = Join-Path $script:Library 'Sousou no Frieren'
            $result.destination | Should -Be $show
            $result.uploader | Should -Be 'Judas'
            $result.seeders | Should -Be 354
            $result.kind | Should -Be 'batch'
            $added = @(Get-Added)
            $added.Count | Should -Be 1
            $added[0] | Should -BeLike '*magnet:?xt=urn:btih:*'
            $added[0] | Should -BeLike "*savepath=$show*"
            $added[0] | Should -BeLike '*contentLayout=NoSubfolder*'
        }

        It 'queues a movie loose into the movie root, leaving the layout alone' {
            (Invoke-Anime @{ Query = 'Your Name'; Movie = $true }).destination | Should -Be $script:Library
            @(Get-Added)[0] | Should -Not -BeLike '*contentLayout*'
        }

        It 'honours anime.preferredUploaders' {
            Set-AnimeConfig @{ preferredUploaders = @('tenrai') }
            (Invoke-Anime).title | Should -BeLike '[[]Tenrai-Sensei]*' -Because 'its 200 point bonus lifts it over Judas, which is no longer preferred'
            $listed = Invoke-Anime @{ List = $true }
            ($listed.items | Where-Object { $_.uploader -eq 'Judas' } | Select-Object -First 1).tags | Should -Not -Contain 'PREFERRED'
        }

        It 'is notFound when nyaa has nothing' {
            Set-Site -Dual '' -Plain ''
            (Invoke-Anime @{ Query = 'zzzqqq' }).status | Should -Be 'notFound'
            Get-Added | Should -BeNullOrEmpty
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
            Get-Added | Should -BeNullOrEmpty
        }

        It 'honours anime.maxResults' {
            Set-AnimeConfig @{ maxResults = 3 }
            @((Invoke-Anime @{ List = $true }).items).Count | Should -Be 3
        }

        It '--pick n queues candidate n from the same numbering' {
            $listed = Invoke-Anime @{ List = $true }
            (Invoke-Anime @{ Pick = 3 }).title | Should -Be $listed.items[2].title
        }

        It 'rejects a --pick outside the list, naming the range' {
            { Invoke-Anime @{ Pick = 0 } } | Should -Throw '*--pick must be between 1 and 12*'
            { Invoke-Anime @{ Pick = 13 } } | Should -Throw '*--pick must be between 1 and 12*'
            Get-Added | Should -BeNullOrEmpty
        }
    }
}
