BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
    function script:Invoke-Manga {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'overlord' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlManga @Arguments }
    }
    $script:SearchRows = @(Invoke-Module 'ConvertFrom-WeebCentralSearchHtml' @{ Html = (Get-DlFixture -Area weebcentral -Name 'search.html' -Raw) } | Select-Object *)
    $script:SearchRows[0].Title = 'Overlord'
    $script:ManhwaSeries = Invoke-Module 'ConvertFrom-WeebCentralSeriesHtml' @{ Html = (Get-DlFixture -Area weebcentral -Name 'series.html' -Raw); Id = '01J76XYDMWWJX3T4BFWR84FQQK' }
    $script:ManhwaSeries.Title = 'Overlord'
    $script:ChapterList = @(Invoke-Module 'ConvertFrom-WeebCentralChapterHtml' @{ Html = (Get-DlFixture -Area weebcentral -Name 'chapters.html' -Raw) })
    $script:NyaaRows = @(Invoke-Module 'ConvertFrom-NyaaSearchHtml' @{ Html = (Get-DlFixture -Area nyaa -Name 'search-overlord.html' -Raw) })
    $script:NovelFiles = @(Invoke-Module 'ConvertFrom-NyaaFileListHtml' @{ Html = (Get-DlFixture -Area nyaa -Name 'view-novel.html' -Raw) })
    $script:MangaFiles = @(Invoke-Module 'ConvertFrom-NyaaFileListHtml' @{ Html = (Get-DlFixture -Area nyaa -Name 'view-manga.html' -Raw) })
}

Describe 'Invoke-DlManga' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Manga'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $script:Series = $script:ManhwaSeries
        $script:Found = $true
        Mock -ModuleName DlScripts Search-WeebCentral { if ($script:Found) { $script:SearchRows } else { @() } }
        Mock -ModuleName DlScripts Get-WeebCentralSeries { $script:Series }
        Mock -ModuleName DlScripts Get-WeebCentralChapterList { $script:ChapterList }
        Mock -ModuleName DlScripts Search-Nyaa { $script:NyaaRows | Select-Object * }
        Mock -ModuleName DlScripts Get-NyaaFileList { if ($Id -eq '1694456') { $script:NovelFiles } else { $script:MangaFiles } }
        $script:Started = @{ Job = $null; Torrent = $null }
        Mock -ModuleName DlScripts Start-DlJob { $script:Started.Job = $Job; 4242 }
        Mock -ModuleName DlScripts Add-DlTorrent {
            $script:Started.Torrent = @{ Tool = $Tool; Title = $Title; Uri = $Uri; SavePath = $SavePath; Data = $Data }
            [pscustomobject]@{ tool = $Tool; status = 'queued'; title = $Title; destination = $SavePath }
        }
        function script:Use-MangaSeries { $s = $script:ManhwaSeries | Select-Object *; $s.Type = 'Manga'; $script:Series = $s }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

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
            Should -Invoke -ModuleName DlScripts Search-Nyaa -Times 0 -Exactly
            $script:Started.Job.id | Should -Be $result.jobId
        }

        It 'saves the job with every chapter listed up front and the series metadata for ComicInfo' {
            $result = Invoke-Manga
            $job = InModuleScope DlScripts -Parameters @{ Id = $result.jobId } { Get-DlJobRecord -Id $Id }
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
            $job = InModuleScope DlScripts -Parameters @{ Id = $result.jobId } { Get-DlJobRecord -Id $Id }
            @($job.state.items.label) | Should -Be @('Chapter 100.5', 'Chapter 317', 'Chapter 318')
        }

        It 'returns the unfinished job when the same chapters are asked for again' {
            $first = Invoke-Manga
            $again = Invoke-Manga
            $again.status | Should -Be 'started'
            $again.jobId | Should -Be $first.jobId
            $again.chapters | Should -Be 7
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 1 -Exactly
        }

        It 'starts a job for only the chapters no unfinished job has' {
            $first = Invoke-Manga @{ From = 100; To = 318 }
            $second = Invoke-Manga
            $second.jobId | Should -Not -Be $first.jobId
            $second.chapters | Should -Be 4
            @($script:Started.Job.state.items.label) | Should -Not -Contain 'Chapter 317'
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
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
        }

        It 'returns notFound when the range holds no chapters' {
            $result = Invoke-Manga @{ From = 5000 }
            $result.status | Should -Be 'notFound'
            $result.message | Should -Be 'No chapters on Weeb Central for Overlord in that range.'
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
        }

        It '--shelf overrides the shelf of the folder and the job' {
            $result = Invoke-Manga @{ Shelf = 'webtoons' }
            $result.shelf | Should -Be 'Webtoons'
            $result.destination | Should -Be (Join-Path (Join-Path $script:Library 'Webtoons') 'Overlord')
        }

        It '--chapters takes the chapters of a Manga series that would otherwise be a torrent' {
            Use-MangaSeries
            (Invoke-Manga @{ Chapters = $true }).status | Should -Be 'started'
            Should -Invoke -ModuleName DlScripts Search-Nyaa -Times 0 -Exactly
        }
    }

    Context 'torrents' {
        It 'queues the best verified torrent of a Manga series in <root>/<Shelf>/<Series>' {
            Use-MangaSeries
            $result = Invoke-Manga
            $result.status | Should -Be 'queued'
            $best = $script:NyaaRows | Where-Object Id -eq '2055077'
            $script:Started.Torrent.Tool | Should -Be 'manga'
            $script:Started.Torrent.Title | Should -Be $best.Title
            $script:Started.Torrent.Uri | Should -Be $best.Magnet
            $script:Started.Torrent.SavePath | Should -Be (Join-Path (Join-Path $script:Library 'Manga') 'Overlord')
            $script:Started.Torrent.Data.seeders | Should -Be $best.Seeders
            $script:Started.Torrent.Data.size | Should -Be $best.Size
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
        }

        It 'uses the query as the series folder when Weeb Central has no match' {
            $script:Found = $false
            Invoke-Manga @{ Query = 'overlord' } | Out-Null
            $script:Started.Torrent.SavePath | Should -Be (Join-Path (Join-Path $script:Library 'Manga') 'overlord')
        }

        It 'still finds a torrent when Weeb Central is unreachable' {
            Mock -ModuleName DlScripts Search-WeebCentral { throw 'offline' }
            (Invoke-Manga @{ Query = 'overlord' }).status | Should -Be 'queued'
        }

        It '--volumes takes a torrent even for a manhwa' {
            (Invoke-Manga @{ Volumes = $true }).status | Should -Be 'queued'
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
        }

        It 'falls back to chapters when no torrent has enough seeders' {
            Use-MangaSeries
            New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), '{"manga":{"minSeeds":5000}}')
            InModuleScope DlScripts { Clear-DlConfigCache }
            (Invoke-Manga).status | Should -Be 'started'
        }
    }

    Context 'nothing to download' {
        It 'returns notFound when neither source has the title' {
            $script:Found = $false
            Mock -ModuleName DlScripts Search-Nyaa { @() }
            $result = Invoke-Manga @{ Query = 'zzqx' }
            $result.status | Should -Be 'notFound'
            $result.message | Should -Be 'Nothing found for zzqx on Weeb Central or nyaa.si.'
        }

        It 'returns notFound for --chapters without a Weeb Central match' {
            $script:Found = $false
            $result = Invoke-Manga @{ Query = 'overlord'; Chapters = $true }
            $result.status | Should -Be 'notFound'
            $result.message | Should -BeLike 'Chapters need a Weeb Central match*'
        }

        It 'returns notFound for --volumes without a usable torrent' {
            Mock -ModuleName DlScripts Get-NyaaFileList { $script:NovelFiles }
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
            Mock -ModuleName DlScripts Resolve-DlDestination { throw "Destination drive 'Q:\' is not connected" }
            { Invoke-Manga } | Should -Throw '*not connected*'
            Should -Invoke -ModuleName DlScripts Search-WeebCentral -Times 0 -Exactly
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
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
            Should -Invoke -ModuleName DlScripts Add-DlTorrent -Times 0 -Exactly
        }

        It '--list marks the torrent the tool would take for a Manga series' {
            Use-MangaSeries
            $result = Invoke-Manga @{ List = $true }
            $result.items[0].picked | Should -BeFalse
            $result.items[1].picked | Should -BeTrue
            $result.items[1].label | Should -BeLike '*<- chosen without --pick'
        }

        It '--list without a Weeb Central match lists only the torrents' {
            $script:Found = $false
            $result = Invoke-Manga @{ Query = 'overlord'; List = $true }
            @($result.items).Count | Should -Be 5
            $result.items[0].kind | Should -Be 'torrent'
            $result.items[0].index | Should -Be 1
        }

        It '--list returns notFound when there is nothing to list' {
            $script:Found = $false
            Mock -ModuleName DlScripts Search-Nyaa { @() }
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
            $script:Started.Torrent.Title | Should -Be ($script:NyaaRows | Where-Object Id -eq '1694456').Title
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
        }

        It '--pick numbers the torrents from 1 when there is no chapters option' {
            $script:Found = $false
            Invoke-Manga @{ Query = 'overlord'; Pick = 1 } | Out-Null
            $script:Started.Torrent.Title | Should -Be ($script:NyaaRows | Where-Object Id -eq '2055077').Title
        }

        It '--pick keeps the chapter range' {
            (Invoke-Manga @{ Pick = 1; From = 317 }).chapters | Should -Be 3
        }

        It '--list shows at most the ten best torrents, and --pick numbers the same list' {
            $script:Many = 1..15 | ForEach-Object { [pscustomobject]@{ Id = "$_"; Title = "Overlord v$_"; Url = "https://nyaa.si/view/$_"; Magnet = "magnet:?n=$_"; Size = '1 MiB'; Seeders = (100 - $_); Leechers = 0 } }
            Mock -ModuleName DlScripts Search-Nyaa { $script:Many }
            $result = Invoke-Manga @{ List = $true }
            @($result.items).Count | Should -Be 11
            $result.items[10].title | Should -Be 'Overlord v10'
            Invoke-Manga @{ Pick = 11 } | Out-Null
            $script:Started.Torrent.Title | Should -Be 'Overlord v10'
            { Invoke-Manga @{ Pick = 12 } } | Should -Throw '*between 1 and 11*'
        }

        It 'rejects --pick outside the options with a usage error naming the range' {
            foreach ($pick in 0, 7) {
                $failure = try { Invoke-Manga @{ Pick = $pick }; $null } catch { $_.Exception }
                $failure.Message | Should -BeLike '--pick must be between 1 and 6*'
                InModuleScope DlScripts -Parameters @{ Failure = $failure } { Test-DlUsageError -Exception $Failure } | Should -BeTrue
            }
            Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
            Should -Invoke -ModuleName DlScripts Add-DlTorrent -Times 0 -Exactly
        }
    }
}
