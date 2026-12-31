# dl manga end to end: matching, shelves, folders and jobs are real; Weeb Central, nyaa.si and qBittorrent are the
# fake HTTP handler, fed the client tests' page captures, and no worker process starts.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Manga {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'overlord' }
        if (-not $Arguments.ContainsKey('Dest')) { $Arguments.Dest = $script:Library }
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlManga @Arguments }
    }
    function script:Get-Page { param([string]$Area, [string]$Name) Get-DlFixture -Area $Area -Name $Name -Raw }
    function script:Set-MangaConfig {
        param([hashtable]$Manga = @{})
        Set-DlTestConfig @{ manga = $Manga; qbittorrent = @{ url = 'http://qbit' }; destinations = @{ manga = $script:Library } }
        InModuleScope DlScripts { Resolve-DlDestination -Media manga } | Should -BeLike "$($script:Root)*"
    }
    # A nyaa.si results table, as the capture lays one out.
    function script:New-NyaaPage {
        param([int]$Count)
        $rows = foreach ($i in 1..$Count) {
            "<tr class=`"default`"><td><a href=`"/view/$i`" title=`"Overlord v$i`">Overlord v$i</a></td><td class=`"text-center`"><a href=`"magnet:?n=$i`">m</a></td>" +
            "<td class=`"text-center`">1 MiB</td><td class=`"text-center`">2026-01-01</td><td class=`"text-center`">$(100 - $i)</td><td class=`"text-center`">0</td><td class=`"text-center`">0</td></tr>"
        }
        return "<table>$($rows -join '')</table>"
    }
    # The search captures, retitled Overlord. -Found $false: Weeb Central knows nothing. -Type: the series' type.
    function script:Set-Site {
        param([bool]$Found = $true, [string]$Type = 'Manhwa', [int]$SearchStatus = 200, [string]$Nyaa = (Get-Page nyaa 'search-overlord.html'), [string]$View = 'view-manga.html')
        $script:Http = Use-DlFakeHttp
        $hits = if ($Found) { (Get-Page weebcentral 'search.html').Replace('Omniscient Reader', 'Overlord') } else { '' }
        $series = (Get-Page weebcentral 'series.html').Replace('Omniscient Reader', 'Overlord').Replace('Manhwa', $Type)
        $script:Http.AddRoute('^POST https://weebcentral\.com/search/simple', (New-DlFakeResponse -Text $hits -Status $SearchStatus))
        $script:Http.AddRoute('^GET https://weebcentral\.com/series/\w+/full-chapter-list', (New-DlFakeResponse -Text (Get-Page weebcentral 'chapters.html')))
        $script:Http.AddRoute('^GET https://weebcentral\.com/series/', (New-DlFakeResponse -Text $series))
        $script:Http.AddRoute('^GET https://nyaa\.si/\?', (New-DlFakeResponse -Text $Nyaa))
        $script:Http.AddRoute('^GET https://nyaa\.si/view/1694456\n', (New-DlFakeResponse -Text (Get-Page nyaa 'view-novel.html')))
        $script:Http.AddRoute('^GET https://nyaa\.si/view/', (New-DlFakeResponse -Text (Get-Page nyaa $View)))
        Add-DlFakeQBittorrent -Handler $script:Http
    }
    function script:Get-Asked { param([string]$Match) @($script:Http.GetRequests() | Where-Object { ([string]$_.Uri) -match $Match }) }
    # What qBittorrent was asked to add: one decoded request body per add.
    function script:Get-Added { @(Get-DlFakeQBittorrentChange -Handler $script:Http | Where-Object { $_ -like 'add *' } | ForEach-Object { [uri]::UnescapeDataString($_) }) }
    function script:Get-MangaJobs { InModuleScope DlScripts { @(Get-DlJobList) } }
    function script:Get-MangaJob { param([string]$Id) InModuleScope DlScripts -Parameters @{ Id = $Id } { Get-DlJobRecord -Id $Id } }
    $script:NyaaRows = @(InModuleScope DlScripts -Parameters @{ Html = (Get-Page nyaa 'search-overlord.html') } { ConvertFrom-NyaaSearchHtml -Html $Html })
}

Describe 'Invoke-DlManga' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Manga'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-MangaConfig
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
        Set-Site
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is registered with a worker, takes the query from position 0 and documents every parameter' {
        $command = InModuleScope DlScripts { Get-DlCommand -Name 'manga' }
        $command.Worker | Should -Be 'Invoke-DlMangaJob'
        $parameter = InModuleScope DlScripts { (Get-Command Invoke-DlManga).Parameters['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $parameter.Position | Should -Be 0
        $parameter.ValueFromRemainingArguments | Should -BeTrue
        $help = InModuleScope DlScripts { Get-Help Invoke-DlManga -Full }
        foreach ($name in 'Query', 'Chapters', 'Volumes', 'From', 'To', 'Shelf', 'List', 'Pick', 'Dest') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
        (InModuleScope DlScripts { (Get-DlConfig -Section 'manga').minSeeds }) | Should -Be 5
        (InModuleScope DlScripts { (Get-DlConfig -Section 'manga').chapterDelayMs }) | Should -Be 500
    }

    Context 'chapters' {
        It 'starts a job for a manhwa without asking nyaa and returns the started shape' {
            $result = Invoke-Manga
            $result.status | Should -Be 'started'
            $result.series | Should -Be 'Overlord'
            $result.shelf | Should -Be 'Manhwa'
            $result.chapters | Should -Be 7
            $result.destination | Should -Be (Join-Path (Join-Path $script:Library 'Manhwa') 'Overlord')
            $result.jobId | Should -Match '^[0-9a-f]{12}$'
            $result.message | Should -Be "Check: dl status $($result.jobId)"
            @(Get-Asked 'nyaa\.si').Count | Should -Be 0
            @(Get-MangaJobs).id | Should -Be $result.jobId
            Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
        }

        It 'saves the job with every chapter listed up front and the series metadata for ComicInfo' {
            $result = Invoke-Manga
            $job = Get-MangaJob $result.jobId
            $job.tool | Should -Be 'manga'
            $job.status | Should -Be 'pending'
            $job.progress.unit | Should -Be 'items'
            $job.progress.total | Should -Be 7
            $job.destination | Should -Be $result.destination
            $job.state.shelf | Should -Be 'Manhwa'
            $job.state.seriesName | Should -Be 'Overlord'
            $job.state.series.Title | Should -Be 'Overlord'
            $job.state.series.Description | Should -Match '^Back then'
            @($job.state.series.Authors) | Should -Be @('Sing-Shong', 'UMI')
            @($job.state.items).Count | Should -Be 7
            $job.state.items[0].label | Should -Be 'Chapter 0'
            $job.state.items[0].status | Should -Be 'pending'
            $job.state.items[2].special | Should -BeTrue
            $job.state.items[3].number | Should -Be '100.5'
        }

        It 'honours --from and --to and skips specials when a range is given' {
            $result = Invoke-Manga @{ From = 100; To = 318 }
            $result.chapters | Should -Be 3
            $job = Get-MangaJob $result.jobId
            @($job.state.items.label) | Should -Be @('Chapter 100.5', 'Chapter 317', 'Chapter 318')
        }

        It 'returns the unfinished job when the same chapters are asked for again' {
            $first = Invoke-Manga
            $again = Invoke-Manga
            $again.status | Should -Be 'started'
            $again.jobId | Should -Be $first.jobId
            $again.chapters | Should -Be 7
            Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
            @(Get-MangaJobs).Count | Should -Be 1
        }

        It 'starts a job for only the chapters no unfinished job has' {
            $first = Invoke-Manga @{ From = 100; To = 318 }
            $second = Invoke-Manga
            $second.jobId | Should -Not -Be $first.jobId
            $second.chapters | Should -Be 4
            @((Get-MangaJob $second.jobId).state.items.label) | Should -Not -Contain 'Chapter 317'
        }

        It 'only lists the chapters whose .cbz is not on disk' {
            $folder = Join-Path (Join-Path $script:Library 'Manhwa') 'Overlord'
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            [System.IO.File]::WriteAllBytes((Join-Path $folder 'Overlord Ch.000.cbz'), [byte[]](1))
            [System.IO.File]::WriteAllBytes((Join-Path $folder 'Overlord Ch.319.cbz'), [byte[]](1))
            (Invoke-Manga).chapters | Should -Be 5
        }

        It 'returns upToDate when every chapter is already there, in a folder spelled differently' {
            $folder = Join-Path (Join-Path $script:Library 'MANHWA') 'overlord'
            foreach ($n in '000', '001', '100.5', '317', '318', '319') { New-Item -ItemType File -Path (Join-Path $folder "overlord Ch.$n.cbz") -Force | Out-Null }
            New-Item -ItemType File -Path (Join-Path (Join-Path $folder 'Specials') 'overlord - Side Story.cbz') -Force | Out-Null
            $result = Invoke-Manga
            $result.status | Should -Be 'upToDate'
            $result.title | Should -Be 'Overlord'
            $result.message | Should -BeLike 'Overlord is up to date*'
            @(Get-MangaJobs).Count | Should -Be 0
        }

        It 'returns notFound when the range holds no chapters' {
            $result = Invoke-Manga @{ From = 5000 }
            $result.status | Should -Be 'notFound'
            $result.message | Should -Be 'No chapters on Weeb Central for Overlord in that range.'
            @(Get-MangaJobs).Count | Should -Be 0
        }

        It '--shelf overrides the shelf of the folder and the job' {
            $result = Invoke-Manga @{ Shelf = 'webtoons' }
            $result.shelf | Should -Be 'Webtoons'
            $result.destination | Should -Be (Join-Path (Join-Path $script:Library 'Webtoons') 'Overlord')
        }

        It '--chapters takes the chapters of a Manga series that would otherwise be a torrent' {
            Set-Site -Type 'Manga'
            (Invoke-Manga @{ Chapters = $true }).status | Should -Be 'started'
            @(Get-Asked 'nyaa\.si').Count | Should -Be 0
        }
    }

    Context 'torrents' {
        It 'queues the best verified torrent of a Manga series in <root>/<Shelf>/<Series>' {
            Set-Site -Type 'Manga'
            $result = Invoke-Manga
            $result.status | Should -Be 'queued'
            $best = $script:NyaaRows | Where-Object Id -eq '2055077'
            $result.tool | Should -Be 'manga'
            $result.title | Should -Be $best.Title
            $result.destination | Should -Be (Join-Path (Join-Path $script:Library 'Manga') 'Overlord')
            $result.seeders | Should -Be $best.Seeders
            $result.size | Should -Be $best.Size
            $added = @(Get-Added)
            $added.Count | Should -Be 1
            $added[0].Contains($best.Magnet) | Should -BeTrue
            $added[0].Contains($result.destination) | Should -BeTrue
            @(Get-MangaJobs).Count | Should -Be 0
        }

        It 'uses the query as the series folder when Weeb Central has no match' {
            Set-Site -Found $false
            (Invoke-Manga @{ Query = 'overlord' }).destination | Should -BeExactly (Join-Path (Join-Path $script:Library 'Manga') 'overlord')
        }

        It 'still finds a torrent when Weeb Central is unreachable' {
            Set-Site -SearchStatus 404
            (Invoke-Manga @{ Query = 'overlord' }).status | Should -Be 'queued'
        }

        It '--volumes takes a torrent even for a manhwa' {
            (Invoke-Manga @{ Volumes = $true }).status | Should -Be 'queued'
            @(Get-MangaJobs).Count | Should -Be 0
        }

        It 'falls back to chapters when no torrent has enough seeders' {
            Set-Site -Type 'Manga'
            Set-MangaConfig -Manga @{ minSeeds = 5000 }
            (Invoke-Manga).status | Should -Be 'started'
        }
    }

    Context 'nothing to download' {
        It 'returns notFound when neither source has the title' {
            Set-Site -Found $false -Nyaa '<table></table>'
            $result = Invoke-Manga @{ Query = 'zzqx' }
            $result.status | Should -Be 'notFound'
            $result.message | Should -Be 'Nothing found for zzqx on Weeb Central or nyaa.si.'
        }

        It 'returns notFound for --chapters without a Weeb Central match' {
            Set-Site -Found $false
            $result = Invoke-Manga @{ Query = 'overlord'; Chapters = $true }
            $result.status | Should -Be 'notFound'
            $result.message | Should -BeLike 'Chapters need a Weeb Central match*'
        }

        It 'returns notFound for --volumes without a usable torrent' {
            Set-Site -View 'view-novel.html'
            $result = Invoke-Manga @{ Volumes = $true }
            $result.status | Should -Be 'notFound'
            $result.message | Should -BeLike 'No usable nyaa.si torrent*'
        }

        It 'rejects --chapters, --from or --to together with --volumes as a usage error' {
            foreach ($arguments in @(@{ Chapters = $true; Volumes = $true }, @{ From = 1; Volumes = $true }, @{ To = 3; Volumes = $true })) {
                $failure = try { Invoke-Manga $arguments; $null } catch { $_.Exception }
                $failure.Message | Should -BeLike '*cannot be combined*'
                InModuleScope DlScripts -Parameters @{ Failure = $failure } { Test-DlUsageError -Exception $Failure } | Should -BeTrue
            }
        }

        It 'refuses a dead drive before searching' {
            $letter = [char[]]'QRSTUVWXYZ' | Where-Object { -not (Test-Path -LiteralPath "${_}:\") } | Select-Object -First 1
            { Invoke-Manga @{ Dest = "${letter}:\Manga" } } | Should -Throw '*not connected*'
            @($script:Http.GetRequests()).Count | Should -Be 0
        }
    }

    Context '--list and --pick' {
        It '--list numbers the Weeb Central chapters first, then the torrents, and starts nothing' {
            $result = Invoke-Manga @{ List = $true }
            $result.status | Should -Be 'listed'
            $result.destination | Should -Be $script:Library
            @($result.items).Count | Should -Be 6
            $first = $result.items[0]
            $first.index | Should -Be 1
            $first.kind | Should -Be 'chapters'
            $first.title | Should -Be 'Overlord'
            $first.type | Should -Be 'Manhwa'
            $first.shelf | Should -Be 'Manhwa'
            $first.chapters | Should -Be 7
            $first.path | Should -Be (Join-Path (Join-Path $script:Library 'Manhwa') 'Overlord')
            $first.label | Should -BeLike '[[]1] Weeb Central chapters: Overlord (Manhwa, Ongoing, 7 chapters, shelf Manhwa) -> * <- chosen without --pick'
            $second = $result.items[1]
            $second.kind | Should -Be 'torrent'
            $second.index | Should -Be 2
            $second.title | Should -Be ($script:NyaaRows | Where-Object Id -eq '2055077').Title
            $second.seeders | Should -Be ($script:NyaaRows | Where-Object Id -eq '2055077').Seeders
            $second.url | Should -Be 'https://nyaa.si/view/2055077'
            $second.files | Should -Be 'comic files'
            @($result.items | Where-Object picked).Count | Should -Be 1
            $result.items[2].files | Should -Be 'rejected: not comic files'
            $result.items[5].files | Should -Be 'not checked'
            $result.message | Should -Be '6 option(s). Download one with: dl manga "overlord" --pick <n>'
            @(Get-MangaJobs).Count | Should -Be 0
            @(Get-Added).Count | Should -Be 0
        }

        It '--list marks the torrent the tool would take for a Manga series' {
            Set-Site -Type 'Manga'
            $result = Invoke-Manga @{ List = $true }
            $result.items[0].picked | Should -BeFalse
            $result.items[1].picked | Should -BeTrue
            $result.items[1].label | Should -BeLike '*<- chosen without --pick'
        }

        It '--list without a Weeb Central match lists only the torrents' {
            Set-Site -Found $false
            $result = Invoke-Manga @{ Query = 'overlord'; List = $true }
            @($result.items).Count | Should -Be 5
            $result.items[0].kind | Should -Be 'torrent'
            $result.items[0].index | Should -Be 1
        }

        It '--list returns notFound when there is nothing to list' {
            Set-Site -Found $false -Nyaa '<table></table>'
            (Invoke-Manga @{ Query = 'zzqx'; List = $true }).status | Should -Be 'notFound'
        }

        It '--pick 1 downloads the chapters' {
            $result = Invoke-Manga @{ Pick = 1 }
            $result.status | Should -Be 'started'
            $result.chapters | Should -Be 7
        }

        It '--pick n downloads that torrent, even when it is not the default and not verified' {
            $result = Invoke-Manga @{ Pick = 3 }
            $result.status | Should -Be 'queued'
            $result.title | Should -Be ($script:NyaaRows | Where-Object Id -eq '1694456').Title
            @(Get-MangaJobs).Count | Should -Be 0
        }

        It '--pick numbers the torrents from 1 when there is no chapters option' {
            Set-Site -Found $false
            (Invoke-Manga @{ Query = 'overlord'; Pick = 1 }).title | Should -Be ($script:NyaaRows | Where-Object Id -eq '2055077').Title
        }

        It '--pick keeps the chapter range' {
            (Invoke-Manga @{ Pick = 1; From = 317 }).chapters | Should -Be 3
        }

        It '--list shows at most the ten best torrents, and --pick numbers the same list' {
            Set-Site -Nyaa (New-NyaaPage -Count 15)
            $result = Invoke-Manga @{ List = $true }
            @($result.items).Count | Should -Be 11
            $result.items[10].title | Should -Be 'Overlord v10'
            (Invoke-Manga @{ Pick = 11 }).title | Should -Be 'Overlord v10'
            { Invoke-Manga @{ Pick = 12 } } | Should -Throw '*between 1 and 11*'
        }

        It 'rejects --pick outside the options with a usage error naming the range' {
            foreach ($pick in 0, 7) {
                $failure = try { Invoke-Manga @{ Pick = $pick }; $null } catch { $_.Exception }
                $failure.Message | Should -BeLike '--pick must be between 1 and 6*'
                InModuleScope DlScripts -Parameters @{ Failure = $failure } { Test-DlUsageError -Exception $Failure } | Should -BeTrue
            }
            @(Get-MangaJobs).Count | Should -Be 0
            @(Get-Added).Count | Should -Be 0
        }
    }
}
