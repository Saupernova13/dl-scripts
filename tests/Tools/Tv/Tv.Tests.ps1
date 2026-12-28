BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Tv {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'Breaking Bad' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlTv @Arguments }
    }
    function script:Set-TvConfig {
        param([string]$Json)
        InModuleScope DlScripts -Parameters @{ Json = $Json } { Write-DlTextFile -Path (Get-DlConfigPath) -Content $Json; Clear-DlConfigCache }
    }
    $script:StrongRows = @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area piratebay -Name 'search-breaking-bad.json' -Raw) } { ConvertFrom-PirateBayJson -Json $Json })
    $script:DramaRows = @(InModuleScope DlScripts -Parameters @{ Text = (Get-DlFixture -Area kisskh -Name 'search-bad-buddy.json' -Raw) } { ConvertFrom-KissKHJsonList -Text $Text })
    $script:Drama = (Get-DlFixture -Area kisskh -Name 'drama-4540.json' -Raw) | ConvertFrom-Json
}

Describe 'Invoke-DlTv' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'TV'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $script:Rows = $script:StrongRows
        $script:BadSize = 1000
        Mock -ModuleName DlScripts Search-PirateBay { $script:Rows }
        Mock -ModuleName DlScripts Search-KissKH { $script:DramaRows }
        Mock -ModuleName DlScripts Get-KissKHDrama { $script:Drama }
        Mock -ModuleName DlScripts Get-KissKHStreamUrl { if ($EpisodeId -eq 0) { $null } else { "https://cdn.test/$EpisodeId.mp4" } }
        Mock -ModuleName DlScripts Get-DlStreamSize { 1000 }
        $script:Started = @{ Job = $null; Torrent = $null }
        Mock -ModuleName DlScripts Start-DlJob { $script:Started.Job = $Job; 4242 }
        Mock -ModuleName DlScripts Add-DlTorrent {
            $script:Started.Torrent = @{ Tool = $Tool; Title = $Title; Uri = $Uri; SavePath = $SavePath; Data = $Data }
            [pscustomobject]@{ tool = $Tool; status = 'queued'; title = $Title; destination = $SavePath }
        }
        function script:Use-WeakTorrents { $script:Rows = @($script:StrongRows | ForEach-Object { $row = $_ | Select-Object *; $row.Seeders = 1; $row }) }
        function script:Use-Show { param([string]$Title) $script:DramaRows = @([pscustomobject]@{ id = 4540; title = $Title; episodesCount = 12 }) }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is registered with a worker, takes the query from position 0, documents every parameter and has its config defaults' {
        $command = InModuleScope DlScripts { Get-DlCommand -Name 'tv' }
        $command.Worker | Should -Be 'Invoke-DlTvJob'
        $parameter = InModuleScope DlScripts { (Get-Command Invoke-DlTv).Parameters['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $parameter.Position | Should -Be 0
        $parameter.ValueFromRemainingArguments | Should -BeTrue
        $help = InModuleScope DlScripts { Get-Help Invoke-DlTv -Full }
        foreach ($name in 'Query', 'Asian', 'Episodes', 'List', 'Pick', 'Dest') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
        $config = InModuleScope DlScripts { Get-DlConfig -Section 'tv' }
        $config.minSeeders | Should -Be 5
        $config.maxResults | Should -Be 50
        $config.kisskhFallback | Should -BeTrue
        $config.kisskhBaseUrl | Should -Be 'https://kisskh.co'
        @($config.kisskhSubLangs) | Should -Be @('en')
        $config.kisskhMaxEpisodeGB | Should -Be 8
    }

    Context 'torrents' {
        It 'queues the best torrent under <Show>, with seeders, size and kind' {
            $result = Invoke-Tv
            $result.status | Should -Be 'queued'
            $result.title | Should -BeLike 'Breaking Bad (2008) Season 1-5*'
            $script:Started.Torrent.SavePath | Should -Be (Join-Path $script:Library 'Breaking Bad (2008)')
            $script:Started.Torrent.Tool | Should -Be 'tv'
            $script:Started.Torrent.Uri | Should -BeLike 'magnet:?xt=urn:btih:B43DF67A*'
            $script:Started.Torrent.Data.seeders | Should -Be 482
            $script:Started.Torrent.Data.kind | Should -Be 'multi-season'
            $script:Started.Torrent.Data.titleMatch | Should -BeTrue
            Should -Invoke -ModuleName DlScripts Search-KissKH -Times 0 -Exactly
        }

        It 'files a season pack under Season NN and a complete series in the show folder' {
            $listed = Invoke-Tv @{ List = $true }
            Invoke-Tv @{ Pick = @($listed.items | Where-Object { $_.title -like 'Breaking Bad Season 1 Complete*' })[0].index } | Out-Null
            $script:Started.Torrent.SavePath | Should -Be (Join-Path (Join-Path $script:Library 'Breaking Bad') 'Season 01')
        }

        It 'warns, flags titleMatch false and still downloads when the best torrent is another show' {
            $script:Rows = @([pscustomobject]@{ Name = 'Cold Case Files 2017 Season 4 Complete 1080p'; Magnet = 'magnet:?xt=urn:btih:AAAA'; Seeders = 50; Leechers = 0; SizeBytes = 1GB })
            $listed = Invoke-Tv @{ Query = 'Cold Case'; List = $true }
            $listed.items[0].titleMatch | Should -BeFalse
            Should -Invoke -ModuleName DlScripts Write-DlLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'WARN' -and $Message -like '*Cold Case Files 2017*different show*Cold Case Files (2017)*' }
            $script:Started.Torrent | Should -BeNullOrEmpty
            (Invoke-Tv @{ Query = 'Cold Case' }).status | Should -Be 'queued'
            $script:Started.Torrent.Data.titleMatch | Should -BeFalse
            Should -Invoke -ModuleName DlScripts Write-DlLog -Times 2 -Exactly -ParameterFilter { $Level -eq 'WARN' -and $Message -like '*different show*' }
        }

        It 'does not warn when the show matches' {
            $listed = Invoke-Tv @{ List = $true }
            $listed.items[0].titleMatch | Should -BeTrue
            Should -Invoke -ModuleName DlScripts Write-DlLog -Times 0 -Exactly -ParameterFilter { $Message -like '*different show*' }
        }

        It 'ignores --episodes for a torrent' {
            (Invoke-Tv @{ Episodes = '1-2' }).status | Should -Be 'queued'
        }

        It 'lists the torrents numbered, tagged and with the default marked, and adds nothing' {
            $result = Invoke-Tv @{ List = $true }
            $result.status | Should -Be 'listed'
            $result.destination | Should -Be $script:Library
            @($result.items).Count | Should -Be 10
            $result.items[0].index | Should -Be 1
            $result.items[0].picked | Should -BeTrue
            $result.items[0].label | Should -BeLike '*<- chosen without --pick'
            $result.items[1].picked | Should -BeFalse
            $pack = @($result.items | Where-Object { $_.title -like 'Breaking Bad Season 1 Complete*' })[0]
            $pack.tags | Should -Be @('SEASON PACK')
            $pack.seeders | Should -Be 160
            $pack.kind | Should -Be 'torrent'
            $result.message | Should -BeLike '*--pick <n>*'
            $script:Started.Torrent | Should -BeNullOrEmpty
            $script:Started.Job | Should -BeNullOrEmpty
        }

        It '--pick n queues candidate n from the same numbering' {
            $listed = Invoke-Tv @{ List = $true }
            Invoke-Tv @{ Pick = 3 } | Out-Null
            $script:Started.Torrent.Title | Should -Be $listed.items[2].title
        }

        It 'rejects a --pick outside the list' {
            { Invoke-Tv @{ Pick = 0 } } | Should -Throw '*--pick must be between 1 and 10*'
            { Invoke-Tv @{ Pick = 11 } } | Should -Throw '*--pick must be between 1 and 10*'
        }

        It 'rejects a bad --episodes before searching' {
            { Invoke-Tv @{ Episodes = '4-1' } } | Should -Throw '*end is before the start*'
            Should -Invoke -ModuleName DlScripts Search-PirateBay -Times 0 -Exactly
        }
    }

    Context 'the KissKH fallback' {
        BeforeEach { Use-Show 'Bad Buddy' }

        It 'uses KissKH when the best torrent is weak and the title matches exactly' {
            Use-WeakTorrents
            $result = Invoke-Tv @{ Query = 'Bad Buddy' }
            $result.status | Should -Be 'started'
            $result.show | Should -Be 'Bad Buddy'
            Should -Invoke -ModuleName DlScripts Add-DlTorrent -Times 0 -Exactly
        }

        It 'uses KissKH when there is no torrent at all' {
            $script:Rows = @()
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'started'
        }

        It 'stays with a healthy torrent' {
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'queued'
            Should -Invoke -ModuleName DlScripts Search-KissKH -Times 0 -Exactly
        }

        It 'keeps the weak torrent when KissKH has no exact match' {
            Use-WeakTorrents
            Use-Show 'Bad Buddy 2'
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'queued'
        }

        It 'keeps the weak torrent when the fallback is switched off' {
            Use-WeakTorrents
            Set-TvConfig '{ "tv": { "kisskhFallback": false } }'
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'queued'
            Should -Invoke -ModuleName DlScripts Search-KissKH -Times 0 -Exactly
        }

        It 'keeps the weak torrent when KissKH cannot be reached' {
            Use-WeakTorrents
            Mock -ModuleName DlScripts Search-KissKH { throw 'offline' }
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'queued'
        }

        It 'treats a failed Pirate Bay search as no torrents' {
            Mock -ModuleName DlScripts Search-PirateBay { throw 'apibay is down' }
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'started'
        }

        It 'honours tv.minSeeders' {
            Set-TvConfig '{ "tv": { "minSeeders": 1000 } }'
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'started'
        }

        It 'lists the torrents then the KissKH option, defaulting to KissKH when it would be used' {
            Use-WeakTorrents
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; List = $true }
            @($result.items).Count | Should -Be 11
            $result.items[0].picked | Should -BeFalse
            $kisskh = $result.items[10]
            $kisskh.kind | Should -Be 'kisskh'
            $kisskh.index | Should -Be 11
            $kisskh.title | Should -Be 'Bad Buddy'
            $kisskh.episodes | Should -Be 12
            $kisskh.path | Should -Be (Join-Path $script:Library 'Bad Buddy')
            $kisskh.picked | Should -BeTrue
            $script:Started.Job | Should -BeNullOrEmpty
        }

        It 'does not offer KissKH in the list when the fallback would not consult it' {
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; List = $true }
            @($result.items | Where-Object { $_.kind -eq 'kisskh' }).Count | Should -Be 0
        }

        It '--pick on the last number of a list with KissKH takes KissKH' {
            Use-WeakTorrents
            (Invoke-Tv @{ Query = 'Bad Buddy'; Pick = 11 }).status | Should -Be 'started'
            (Invoke-Tv @{ Query = 'Bad Buddy'; Pick = 2 }).status | Should -Be 'queued'
        }
    }

    Context '--asian' {
        BeforeEach { Use-Show 'Bad Buddy' }

        It 'goes straight to KissKH and never searches torrents' {
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).status | Should -Be 'started'
            Should -Invoke -ModuleName DlScripts Search-PirateBay -Times 0 -Exactly
        }

        It 'matches loosely: a title that starts with the query' {
            Use-Show 'Bad Buddy The Series'
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).status | Should -Be 'started'
        }

        It 'is notFound when KissKH has no match, without trying torrents' {
            Use-Show 'Something Else'
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            $result.status | Should -Be 'notFound'
            Should -Invoke -ModuleName DlScripts Search-PirateBay -Times 0 -Exactly
        }

        It 'lists only the KissKH option' {
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; List = $true }
            @($result.items).Count | Should -Be 1
            $result.items[0].kind | Should -Be 'kisskh'
            $result.items[0].picked | Should -BeTrue
        }

        It 'fails when KissKH cannot be reached' {
            Mock -ModuleName DlScripts Search-KissKH { throw 'offline' }
            { Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true } } | Should -Throw '*offline*'
        }
    }

    Context 'the KissKH job' {
        BeforeEach { Use-Show 'Bad Buddy' }

        It 'starts a bytes job with every episode, the sizes summed and the config carried in its state' {
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            $result.show | Should -Be 'Bad Buddy'
            $result.episodes | Should -Be 12
            $result.bytes | Should -Be 12000
            $result.destination | Should -Be (Join-Path $script:Library 'Bad Buddy')
            $result.jobId | Should -Match '^[0-9a-f]{12}$'
            $result.message | Should -Be "Check: dl status $($result.jobId)"
            $job = InModuleScope DlScripts -Parameters @{ Id = $result.jobId } { Get-DlJobRecord -Id $Id }
            $job.tool | Should -Be 'tv'
            $job.status | Should -Be 'pending'
            $job.progress.unit | Should -Be 'bytes'
            $job.progress.total | Should -Be 12000
            $job.state.dramaId | Should -Be 4540
            $job.state.baseUrl | Should -Be 'https://kisskh.co'
            @($job.state.subLangs) | Should -Be @('en')
            $job.state.maxEpisodeGB | Should -Be 8
            @($job.state.items).Count | Should -Be 12
            $job.state.items[0].label | Should -Be 'E01'
            $job.state.items[0].status | Should -Be 'pending'
            $script:Started.Job.id | Should -Be $result.jobId
        }

        It 'honours --episodes' {
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '3-4' }
            $result.episodes | Should -Be 2
            $script:Started.Job.state.items[0].label | Should -Be 'E03'
        }

        It 'is notFound for a range with no episodes' {
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '40-' }).status | Should -Be 'notFound'
        }

        It 'counts items instead of bytes when a size is unknown' {
            $firstId = ($script:Drama.episodes | Sort-Object -Property number | Select-Object -First 1).id
            Mock -ModuleName DlScripts Get-DlStreamSize { $null } -ParameterFilter ([scriptblock]::Create("`$Uri -like '*/$firstId.mp4'"))
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-2' }
            $job = InModuleScope DlScripts -Parameters @{ Id = $result.jobId } { Get-DlJobRecord -Id $Id }
            $job.progress.unit | Should -Be 'items'
            $job.progress.total | Should -Be 2
            $result.bytes | Should -BeNullOrEmpty
        }

        It 'leaves out unreleased episodes and says so' {
            $firstId = ($script:Drama.episodes | Sort-Object -Property number | Select-Object -First 1).id
            Mock -ModuleName DlScripts Get-KissKHStreamUrl { $null } -ParameterFilter ([scriptblock]::Create("`$EpisodeId -eq $firstId"))
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-2' }
            $result.episodes | Should -Be 1
            @($result.notReleased) | Should -Be @('E01')
        }

        It 'is notFound when nothing is released yet' {
            Mock -ModuleName DlScripts Get-KissKHStreamUrl { $null }
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1' }).status | Should -Be 'notFound'
        }

        It 'is upToDate when every episode is already on disk, and starts no job' {
            $folder = Join-Path $script:Library 'Bad Buddy'
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            [System.IO.File]::WriteAllBytes((Join-Path $folder 'Bad Buddy S01E01.mp4'), [byte[]](1))
            [System.IO.File]::WriteAllBytes((Join-Path $folder 'Bad Buddy S01E02.ts'), [byte[]](1))
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-2' }
            $result.status | Should -Be 'upToDate'
            $result.destination | Should -Be $folder
            $script:Started.Job | Should -BeNullOrEmpty
        }

        It 'skips the episodes on disk and fetches the rest' {
            $folder = Join-Path $script:Library 'Bad Buddy'
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            [System.IO.File]::WriteAllBytes((Join-Path $folder 'Bad Buddy S01E01.mp4'), [byte[]](1))
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-3' }
            $result.episodes | Should -Be 2
            @($script:Started.Job.state.items | ForEach-Object { $_.label }) | Should -Be @('E02', 'E03')
        }

        It 'returns the running job when the same show is asked for again' {
            $first = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            $again = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '2-3' }
            $again.status | Should -Be 'started'
            $again.jobId | Should -Be $first.jobId
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 1 -Exactly
        }

        It 'continues a paused job for the same episodes' {
            $first = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            InModuleScope DlScripts -Parameters @{ Id = $first.jobId } { $job = Get-DlJobRecord -Id $Id; $job.status = 'paused'; Save-DlJob -Job $job }
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).jobId | Should -Be $first.jobId
            (InModuleScope DlScripts -Parameters @{ Id = $first.jobId } { (Get-DlJobRecord -Id $Id).status }) | Should -Be 'pending'
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 2 -Exactly
        }

        It 'starts a job for only the episodes no unfinished job has' {
            $first = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-2' }
            $second = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-4' }
            $second.jobId | Should -Not -Be $first.jobId
            @($script:Started.Job.state.items | ForEach-Object { $_.label }) | Should -Be @('E03', 'E04')
        }

        It 'starts a new job after a failed one' {
            $first = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            InModuleScope DlScripts -Parameters @{ Id = $first.jobId } { Complete-DlJob -Job (Get-DlJobRecord -Id $Id) -Status failed -Message 'boom' }
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).jobId | Should -Not -Be $first.jobId
        }

        It 'reads the sub languages and the size cap from the config' {
            Set-TvConfig '{ "tv": { "kisskhSubLangs": ["en", "ar"], "kisskhMaxEpisodeGB": 2 } }'
            Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true } | Out-Null
            @($script:Started.Job.state.subLangs) | Should -Be @('en', 'ar')
            $script:Started.Job.state.maxEpisodeGB | Should -Be 2
        }

        It 'asks KissKH at the configured base URL' {
            Set-TvConfig '{ "tv": { "kisskhBaseUrl": "https://mirror.test/" } }'
            Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true } | Out-Null
            Should -Invoke -ModuleName DlScripts Search-KissKH -ParameterFilter { $BaseUrl -eq 'https://mirror.test' }
        }
    }

    It 'is notFound when neither source has the show' {
        $script:Rows = @()
        Mock -ModuleName DlScripts Search-KissKH { @() }
        $result = Invoke-Tv @{ Query = 'Nothing Here' }
        $result.status | Should -Be 'notFound'
        $result.title | Should -Be 'Nothing Here'
    }
}
