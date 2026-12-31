# dl tv end to end: The Pirate Bay, KissKH and qBittorrent are the fake HTTP handler, fed the client tests'
# captures; jobs are real and no worker process starts.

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
        param([hashtable]$Tv = @{})
        Set-DlTestConfig @{ tv = $Tv; qbittorrent = @{ url = 'http://qbit' }; destinations = @{ tv = $script:Library; anime_series = (Join-Path $script:Root 'Anime') } }
        InModuleScope DlScripts { Resolve-DlDestination -Media tv } | Should -BeLike "$($script:Root)*"
    }
    # A fresh site. -Show is the one title KissKH finds; -Unreleased and -NoSize are episode ids; a -*Status of 404 fails that search.
    function script:Set-Site {
        param([string]$Torrents = $script:Strong, [string]$Show = 'Bad Buddy', [long[]]$Unreleased = @(), [long[]]$NoSize = @(), [int]$PirateStatus = 200, [int]$KissStatus = 200)
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('^GET https://apibay\.org/q\.php', (New-DlFakeResponse -Text $Torrents -Status $PirateStatus))
        $hits = if ($Show) { "[{`"id`":4540,`"title`":`"$Show`",`"episodesCount`":12}]" } else { '[]' }
        $script:Http.AddRoute('^GET https://(kisskh\.co|mirror\.test)/api/DramaList/Search', (New-DlFakeResponse -Text $hits -Status $KissStatus))
        $script:Http.AddRoute('^GET https://(kisskh\.co|mirror\.test)/api/DramaList/Drama/4540', (New-DlFakeResponse -Text $script:Drama))
        foreach ($id in $script:EpisodeIds) {
            $video = if ($Unreleased -contains $id) { '' } else { "https://cdn.test/$id.mp4" }
            $script:Http.AddRoute("/api/DramaList/Episode/$id\.png", (New-DlFakeResponse -Json @{ Video = $video }))
        }
        foreach ($id in $NoSize) { $script:Http.AddRoute("https://cdn\.test/$id\.mp4", (New-DlFakeResponse -Status 404)) }
        $script:Http.AddRoute('^HEAD https://cdn\.test/', (New-DlFakeResponse -Bytes (New-DlTestBytes -Length 1000)))
        Add-DlFakeQBittorrent -Handler $script:Http
    }
    function script:Get-Asked { param([string]$Match) @($script:Http.GetRequests() | Where-Object { ([string]$_.Uri) -match $Match }) }
    # What qBittorrent was asked to add: one decoded request body per add.
    function script:Get-Added { @(Get-DlFakeQBittorrentChange -Handler $script:Http | Where-Object { $_ -like 'add *' } | ForEach-Object { [System.Net.WebUtility]::UrlDecode($_) }) }
    function script:Get-TvJobs { InModuleScope DlScripts { @(Get-DlJobList) } }
    function script:Get-TvJob { param([string]$Id) InModuleScope DlScripts -Parameters @{ Id = $Id } { Get-DlJobRecord -Id $Id } }
    function script:Get-Warned { @([System.IO.File]::ReadAllLines($script:Log) | Where-Object { $_ -like '*WARN*different show*' }) }
    $script:Strong = Get-DlFixture -Area piratebay -Name 'search-breaking-bad.json' -Raw
    $script:Weak = $script:Strong -replace '"seeders":"\d+"', '"seeders":"1"'
    $script:Drama = Get-DlFixture -Area kisskh -Name 'drama-4540.json' -Raw
    $script:EpisodeIds = @(($script:Drama | ConvertFrom-Json).episodes | Sort-Object -Property number | ForEach-Object { [long]$_.id })
}

Describe 'Invoke-DlTv' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'TV'
        $script:Log = Join-Path $script:Root 'tv.log'
        InModuleScope DlScripts -Parameters @{ Log = $script:Log } { Set-DlLogOption -Quiet:$true -FilePath $Log }
        Set-TvConfig
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
        # Stream sizes are asked on a session of their own.
        Mock -ModuleName DlScripts New-DlHttpClientHandler { $script:Http }
        Set-Site
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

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
            $result.destination | Should -Be (Join-Path $script:Library 'Breaking Bad (2008)')
            $result.seeders | Should -Be 482
            $result.kind | Should -Be 'multi-season'
            $result.titleMatch | Should -BeTrue
            $added = @(Get-Added)
            $added.Count | Should -Be 1
            $added[0] | Should -BeLike '*magnet:?xt=urn:btih:B43DF67A*'
            $added[0] | Should -BeLike "*savepath=$($result.destination)*"
            @(Get-Asked 'kisskh').Count | Should -Be 0
        }

        It 'files a season pack under Season NN and a complete series in the show folder' {
            $listed = Invoke-Tv @{ List = $true }
            $pick = @($listed.items | Where-Object { $_.title -like 'Breaking Bad Season 1 Complete*' })[0].index
            (Invoke-Tv @{ Pick = $pick }).destination | Should -Be (Join-Path (Join-Path $script:Library 'Breaking Bad') 'Season 01')
        }

        It 'warns, flags titleMatch false and still downloads when the best torrent is another show' {
            Set-Site -Torrents '[{"id":"1","name":"Cold Case Files 2017 Season 4 Complete 1080p","info_hash":"AAAA","leechers":"0","seeders":"50","size":"1073741824"}]'
            $listed = Invoke-Tv @{ Query = 'Cold Case'; List = $true }
            $listed.items[0].titleMatch | Should -BeFalse
            @(Get-Warned).Count | Should -Be 1
            @(Get-Warned)[0] | Should -BeLike '*Cold Case Files 2017*different show*Cold Case Files (2017)*'
            Get-Added | Should -BeNullOrEmpty
            $result = Invoke-Tv @{ Query = 'Cold Case' }
            $result.status | Should -Be 'queued'
            $result.titleMatch | Should -BeFalse
            @(Get-Warned).Count | Should -Be 2
        }

        It 'does not warn when the show matches' {
            $listed = Invoke-Tv @{ List = $true }
            $listed.items[0].titleMatch | Should -BeTrue
            Get-Warned | Should -BeNullOrEmpty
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
            Get-Added | Should -BeNullOrEmpty
            Get-TvJobs | Should -BeNullOrEmpty
        }

        It '--pick n queues candidate n from the same numbering' {
            $listed = Invoke-Tv @{ List = $true }
            (Invoke-Tv @{ Pick = 3 }).title | Should -Be $listed.items[2].title
        }

        It 'rejects a --pick outside the list' {
            { Invoke-Tv @{ Pick = 0 } } | Should -Throw '*--pick must be between 1 and 10*'
            { Invoke-Tv @{ Pick = 11 } } | Should -Throw '*--pick must be between 1 and 10*'
        }

        It 'rejects a bad --episodes before searching' {
            { Invoke-Tv @{ Episodes = '4-1' } } | Should -Throw '*end is before the start*'
            @(Get-Asked 'apibay').Count | Should -Be 0
        }
    }

    Context 'the KissKH fallback' {
        It 'uses KissKH when the best torrent is weak and the title matches exactly' {
            Set-Site -Torrents $script:Weak
            $result = Invoke-Tv @{ Query = 'Bad Buddy' }
            $result.status | Should -Be 'started'
            $result.show | Should -Be 'Bad Buddy'
            Get-Added | Should -BeNullOrEmpty
        }

        It 'uses KissKH when there is no torrent at all' {
            Set-Site -Torrents '[]'
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'started'
        }

        It 'stays with a healthy torrent' {
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'queued'
            @(Get-Asked 'kisskh').Count | Should -Be 0
        }

        It 'keeps the weak torrent when KissKH has no exact match' {
            Set-Site -Torrents $script:Weak -Show 'Bad Buddy 2'
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'queued'
        }

        It 'keeps the weak torrent when the fallback is switched off' {
            Set-Site -Torrents $script:Weak
            Set-TvConfig @{ kisskhFallback = $false }
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'queued'
            @(Get-Asked 'kisskh').Count | Should -Be 0
        }

        It 'keeps the weak torrent when KissKH cannot be reached' {
            Set-Site -Torrents $script:Weak -KissStatus 404
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'queued'
        }

        It 'treats a failed Pirate Bay search as no torrents' {
            Set-Site -PirateStatus 404
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'started'
        }

        It 'honours tv.minSeeders' {
            Set-TvConfig @{ minSeeders = 1000 }
            (Invoke-Tv @{ Query = 'Bad Buddy' }).status | Should -Be 'started'
        }

        It 'lists the torrents then the KissKH option, defaulting to KissKH when it would be used' {
            Set-Site -Torrents $script:Weak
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
            Get-TvJobs | Should -BeNullOrEmpty
        }

        It 'does not offer KissKH in the list when the fallback would not consult it' {
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; List = $true }
            @($result.items | Where-Object { $_.kind -eq 'kisskh' }).Count | Should -Be 0
        }

        It '--pick on the last number of a list with KissKH takes KissKH' {
            Set-Site -Torrents $script:Weak
            (Invoke-Tv @{ Query = 'Bad Buddy'; Pick = 11 }).status | Should -Be 'started'
            (Invoke-Tv @{ Query = 'Bad Buddy'; Pick = 2 }).status | Should -Be 'queued'
        }
    }

    Context '--asian' {
        It 'goes straight to KissKH and never searches torrents' {
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).status | Should -Be 'started'
            @(Get-Asked 'apibay').Count | Should -Be 0
        }

        It 'matches loosely: a title that starts with the query' {
            Set-Site -Show 'Bad Buddy The Series'
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).status | Should -Be 'started'
        }

        It 'is notFound when KissKH has no match, without trying torrents' {
            Set-Site -Show 'Something Else'
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).status | Should -Be 'notFound'
            @(Get-Asked 'apibay').Count | Should -Be 0
        }

        It 'lists only the KissKH option' {
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; List = $true }
            @($result.items).Count | Should -Be 1
            $result.items[0].kind | Should -Be 'kisskh'
            $result.items[0].picked | Should -BeTrue
        }

        It 'fails when KissKH cannot be reached' {
            Set-Site -KissStatus 404
            { Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true } } | Should -Throw '*404*'
        }
    }

    Context 'the KissKH job' {
        It 'starts a bytes job with every episode, the sizes summed and the config carried in its state' {
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            $result.show | Should -Be 'Bad Buddy'
            $result.episodes | Should -Be 12
            $result.bytes | Should -Be 12000
            $result.destination | Should -Be (Join-Path $script:Library 'Bad Buddy')
            $result.jobId | Should -Match '^[0-9a-f]{12}$'
            $result.message | Should -Be "Check: dl status $($result.jobId)"
            $job = Get-TvJob $result.jobId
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
            Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly -ParameterFilter { $ArgumentList -contains $result.jobId }
        }

        It 'honours --episodes' {
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '3-4' }
            $result.episodes | Should -Be 2
            (Get-TvJob $result.jobId).state.items[0].label | Should -Be 'E03'
        }

        It 'is notFound for a range with no episodes' {
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '40-' }).status | Should -Be 'notFound'
        }

        It 'counts items instead of bytes when a size is unknown' {
            Set-Site -NoSize $script:EpisodeIds[0]
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-2' }
            $job = Get-TvJob $result.jobId
            $job.progress.unit | Should -Be 'items'
            $job.progress.total | Should -Be 2
            $result.bytes | Should -BeNullOrEmpty
        }

        It 'leaves out unreleased episodes and says so' {
            Set-Site -Unreleased $script:EpisodeIds[0]
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-2' }
            $result.episodes | Should -Be 1
            @($result.notReleased) | Should -Be @('E01')
        }

        It 'is notFound when nothing is released yet' {
            Set-Site -Unreleased $script:EpisodeIds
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
            Get-TvJobs | Should -BeNullOrEmpty
        }

        It 'skips the episodes on disk and fetches the rest' {
            $folder = Join-Path $script:Library 'Bad Buddy'
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            [System.IO.File]::WriteAllBytes((Join-Path $folder 'Bad Buddy S01E01.mp4'), [byte[]](1))
            $result = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-3' }
            $result.episodes | Should -Be 2
            @((Get-TvJob $result.jobId).state.items | ForEach-Object { $_.label }) | Should -Be @('E02', 'E03')
        }

        It 'returns the running job when the same show is asked for again' {
            $first = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            $again = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '2-3' }
            $again.status | Should -Be 'started'
            $again.jobId | Should -Be $first.jobId
            Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
        }

        It 'continues a paused job for the same episodes' {
            $first = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            InModuleScope DlScripts -Parameters @{ Id = $first.jobId } { $job = Get-DlJobRecord -Id $Id; $job.status = 'paused'; Save-DlJob -Job $job }
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).jobId | Should -Be $first.jobId
            (InModuleScope DlScripts -Parameters @{ Id = $first.jobId } { (Get-DlJobRecord -Id $Id).status }) | Should -Be 'pending'
            Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 2 -Exactly
        }

        It 'starts a job for only the episodes no unfinished job has' {
            $first = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-2' }
            $second = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true; Episodes = '1-4' }
            $second.jobId | Should -Not -Be $first.jobId
            @((Get-TvJob $second.jobId).state.items | ForEach-Object { $_.label }) | Should -Be @('E03', 'E04')
        }

        It 'starts a new job after a failed one' {
            $first = Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }
            InModuleScope DlScripts -Parameters @{ Id = $first.jobId } { Complete-DlJob -Job (Get-DlJobRecord -Id $Id) -Status failed -Message 'boom' }
            (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).jobId | Should -Not -Be $first.jobId
        }

        It 'reads the sub languages and the size cap from the config' {
            Set-TvConfig @{ kisskhSubLangs = @('en', 'ar'); kisskhMaxEpisodeGB = 2 }
            $job = Get-TvJob (Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true }).jobId
            @($job.state.subLangs) | Should -Be @('en', 'ar')
            $job.state.maxEpisodeGB | Should -Be 2
        }

        It 'asks KissKH at the configured base URL' {
            Set-TvConfig @{ kisskhBaseUrl = 'https://mirror.test/' }
            Invoke-Tv @{ Query = 'Bad Buddy'; Asian = $true } | Out-Null
            @(Get-Asked '^https://mirror\.test/api/').Count | Should -BeGreaterThan 0
            @(Get-Asked 'kisskh\.co').Count | Should -Be 0
        }
    }

    It 'is notFound when neither source has the show' {
        Set-Site -Torrents '[]' -Show ''
        $result = Invoke-Tv @{ Query = 'Nothing Here' }
        $result.status | Should -Be 'notFound'
        $result.title | Should -Be 'Nothing Here'
    }
}
