# The manga worker and its control, with the real Weeb Central client over the fake HTTP handler.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    function script:New-Item2 {
        param([string]$Id, [string]$Number, [string]$Label, [string]$Status = 'pending')
        [pscustomobject]@{ id = $Id; label = $Label; number = $Number; special = (-not $Number); status = $Status; error = '' }
    }
    function script:New-MangaJob {
        param([object[]]$Items, [string]$Folder)
        $series = [pscustomobject]@{ Id = 'S1'; Title = 'Omniscient Reader'; Url = 'https://weebcentral.com/series/S1'; Authors = @('UMI'); Tags = @('Action'); Type = 'Manhwa'; Status = 'Ongoing'; Year = 2020; Description = 'A reader.' }
        InModuleScope DlScripts -Parameters @{ Items = $Items; Folder = $Folder; Series = $series } {
            New-DlJob -Tool 'manga' -Title 'Omniscient Reader' -Destination $Folder -Unit items -Total @($Items).Count `
                -State @{ series = $Series; seriesName = 'Omniscient Reader'; shelf = 'Manhwa'; items = $Items }
        }
    }
    function script:Invoke-Worker {
        param([string]$Id)
        InModuleScope DlScripts -Parameters @{ Id = $Id } {
            $job = Get-DlJobRecord -Id $Id
            $outcome = Invoke-DlMangaJob -Job $job
            @{ Job = $job; Outcome = $outcome }
        }
    }
}

Describe 'Invoke-DlMangaJob' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Folder = Join-Path $script:Root 'Omniscient Reader'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Http = Use-DlFakeHttp
        # idbad's one page is missing the first time it is asked for, and there the next.
        $script:Http.AddRoute('^GET https://x\.test/bad\.png', (New-DlFakeResponse -Status 404))
        $script:Http.AddRoute('^GET https://x\.test/bad\.png', (New-DlFakeResponse -Bytes ([byte[]](1, 2, 3, 4))))
        $script:Http.AddRoute('^GET https://x\.test/', (New-DlFakeResponse -Bytes ([byte[]](1, 2, 3, 4))))
        $pages = @{ idbad = @('bad.png'); idnone = @() }
        foreach ($id in 'id1', 'id2', 'id3', 'id7', 'idsp', 'idbad', 'idnone') {
            $names = if ($pages.ContainsKey($id)) { $pages[$id] } else { @("$id-001.png", "$id-002.jpg?v=1", "$id-003.webp") }
            $html = (@($names | ForEach-Object { "<img src=`"https://x.test/$_`">" }) -join '') + '<img src="/static/broken.jpg">'
            $script:Http.AddRoute("^GET https://weebcentral\.com/chapters/$id/images", (New-DlFakeResponse -Text $html))
        }
        function script:Get-Asked { param([string]$Id) @($script:Http.GetRequests() | Where-Object { ([string]$_.Uri) -match "/chapters/$Id/images" }) }
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'skips done and on-disk chapters, records a failure, writes specials and carries on' {
        New-Item -ItemType Directory -Path $script:Folder -Force | Out-Null
        $existing = Join-Path $script:Folder 'Omniscient Reader Ch.001.cbz'
        [System.IO.File]::WriteAllBytes($existing, [byte[]](9, 9, 9))
        $items = @((New-Item2 'id1' '1' 'Chapter 1'), (New-Item2 'idbad' '2' 'Chapter 2'), (New-Item2 'id3' '3' 'Chapter 3'), (New-Item2 'idsp' '' 'Side Story'), (New-Item2 'id0' '0' 'Chapter 0' 'done'))
        $job = New-MangaJob $items $script:Folder
        $run = Invoke-Worker $job.id

        $run.Outcome.Status | Should -Be 'failed'
        $run.Outcome.Message | Should -Be '1 of 5 chapters failed: Chapter 2'
        [System.IO.File]::ReadAllBytes($existing).Length | Should -Be 3
        Test-Path -LiteralPath (Join-Path $script:Folder 'Omniscient Reader Ch.003.cbz') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Folder 'Omniscient Reader Ch.002.cbz') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Folder 'Omniscient Reader Ch.000.cbz') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path (Join-Path $script:Folder 'Specials') 'Omniscient Reader - Side Story.cbz') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:Folder -Recurse -Filter '*.part').Count | Should -Be 0
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'failed', 'done', 'done', 'done')
        $run.Job.state.items[1].error | Should -BeLike 'Page 1 of Chapter 2 failed*404*'
        $run.Job.progress.done | Should -Be 4
        $run.Job.progress.total | Should -Be 5
        $run.Job.progress.current | Should -Be ''
        $saved = InModuleScope DlScripts -Parameters @{ Id = $job.id } { Get-DlJobRecord -Id $Id }
        $saved.state.items[1].status | Should -Be 'failed'
        @(Get-Asked '\w+').Count | Should -Be 3
    }

    It 'writes ComicInfo.xml first, then the pages in order, named by their extension' {
        $job = New-MangaJob @(, (New-Item2 'id7' '7' 'Chapter 7')) $script:Folder
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'completed'
        $zip = [System.IO.Compression.ZipFile]::OpenRead((Join-Path $script:Folder 'Omniscient Reader Ch.007.cbz'))
        try {
            @($zip.Entries.FullName) | Should -Be @('ComicInfo.xml', '001.png', '002.jpg', '003.webp')
            $reader = New-Object System.IO.StreamReader($zip.Entries[0].Open())
            $xml = [xml]$reader.ReadToEnd()
            $reader.Dispose()
            $xml.ComicInfo.Series | Should -Be 'Omniscient Reader'
            $xml.ComicInfo.Number | Should -Be '7'
            $xml.ComicInfo.PageCount | Should -Be '3'
            $xml.ComicInfo.Manga | Should -Be 'No'
        } finally { $zip.Dispose() }
    }

    It 'pauses between downloaded chapters only, through the delay helper' {
        New-Item -ItemType Directory -Path $script:Folder -Force | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $script:Folder 'Omniscient Reader Ch.001.cbz'), [byte[]](1))
        $items = @((New-Item2 'id1' '1' 'Chapter 1'), (New-Item2 'id2' '2' 'Chapter 2'), (New-Item2 'id3' '3' 'Chapter 3'))
        $run = Invoke-Worker (New-MangaJob $items $script:Folder).id
        $run.Outcome.Status | Should -Be 'completed'
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 1 -Exactly -ParameterFilter { $Seconds -eq 0.5 }
    }

    It 'does not pause when manga.chapterDelayMs is 0' {
        Set-DlTestConfig @{ manga = @{ chapterDelayMs = 0 } }
        $items = @((New-Item2 'id1' '1' 'Chapter 1'), (New-Item2 'id2' '2' 'Chapter 2'))
        Invoke-Worker (New-MangaJob $items $script:Folder).id | Out-Null
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 0 -Exactly
    }

    It 'fails a chapter that has no page images' {
        $run = Invoke-Worker (New-MangaJob @(, (New-Item2 'idnone' '5' 'Chapter 5')) $script:Folder).id
        $run.Outcome.Status | Should -Be 'failed'
        $run.Job.state.items[0].error | Should -BeLike 'No page images for Chapter 5*'
    }

    It 'resumes: done chapters are not fetched again and a failed one is retried to completion' {
        $items = @((New-Item2 'id1' '1' 'Chapter 1'), (New-Item2 'idbad' '2' 'Chapter 2'))
        $job = New-MangaJob $items $script:Folder
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'failed'
        $second = Invoke-Worker $job.id
        $second.Outcome.Status | Should -Be 'completed'
        $second.Outcome.Message | Should -Be "2 chapters in $($script:Folder)"
        $second.Job.progress.done | Should -Be 2
        @(Get-Asked 'id1').Count | Should -Be 1
        @(Get-Asked 'idbad').Count | Should -Be 2
        Test-Path -LiteralPath (Join-Path $script:Folder 'Omniscient Reader Ch.002.cbz') | Should -BeTrue
    }

    It 'runs end to end through the job runner, which records the outcome' {
        $job = New-MangaJob @(, (New-Item2 'id1' '1' 'Chapter 1')) $script:Folder
        $record = InModuleScope DlScripts -Parameters @{ Id = $job.id } { Invoke-DlJobWorker -Id $Id }
        $record.status | Should -Be 'completed'
        $record.pid | Should -Be $PID
        $record.message | Should -Be "1 chapters in $($script:Folder)"
    }
}

Describe 'Invoke-DlMangaControl' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Items = @((New-Item2 'C1' '1' 'Ch 1' 'done'), (New-Item2 'C2' '2' 'Ch 2'), (New-Item2 'C3' '' 'Special: Extra'))
        $script:Job = [pscustomobject]@{ destination = $script:Root; state = [pscustomobject]@{ seriesName = 'Omniscient Reader'; items = $script:Items } }
        $script:Path = {
            param($Item)
            InModuleScope DlScripts -Parameters @{ Job = $script:Job; Item = $Item } {
                Get-MangaChapterPath -Folder $Job.destination -Series $Job.state.seriesName -Chapter (ConvertTo-MangaChapter -Item $Item)
            }
        }
        foreach ($item in $script:Items) {
            $path = & $script:Path $item
            New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
            [System.IO.File]::WriteAllBytes("$path.part", [byte[]](1))
        }
        [System.IO.File]::WriteAllBytes((& $script:Path $script:Items[0]), [byte[]](1))
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'removes the .cbz.part of chapters not done, specials included, and keeps every .cbz' {
        InModuleScope DlScripts -Parameters @{ Job = $script:Job } { Invoke-DlMangaControl -Job $Job -Action remove }
        Test-Path -LiteralPath ((& $script:Path $script:Items[1]) + '.part') | Should -BeFalse
        Test-Path -LiteralPath ((& $script:Path $script:Items[2]) + '.part') | Should -BeFalse
        Test-Path -LiteralPath ((& $script:Path $script:Items[0]) + '.part') | Should -BeTrue
        Test-Path -LiteralPath (& $script:Path $script:Items[0]) | Should -BeTrue
    }

    It 'deletes nothing for check and pause' {
        foreach ($action in 'check', 'pause') {
            InModuleScope DlScripts -Parameters @{ Job = $script:Job; Action = $action } { Invoke-DlMangaControl -Job $Job -Action $Action }
        }
        Test-Path -LiteralPath ((& $script:Path $script:Items[1]) + '.part') | Should -BeTrue
    }
}
