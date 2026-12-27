BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-Item2 {
        param([int]$Number, [long]$Size = 1000, [string]$Status = 'pending')
        [pscustomobject]@{ id = [long](900 + $Number); number = $Number; label = ('E{0:D2}' -f $Number); sizeBytes = $Size; status = $Status; error = '' }
    }
    function script:New-TvJob {
        param([object[]]$Items, [string]$Folder, [string]$Unit = 'bytes', [double]$MaxGB = 8, [string[]]$Langs = @('en'))
        InModuleScope DlScripts -Parameters @{ Items = $Items; Folder = $Folder; Unit = $Unit; MaxGB = $MaxGB; Langs = $Langs } {
            $total = if ($Unit -eq 'bytes') { [long](@($Items | ForEach-Object { $_.sizeBytes } | Measure-Object -Sum).Sum) } else { [long]@($Items).Count }
            New-DlJob -Tool 'tv' -Title 'Bad Buddy' -Destination $Folder -Unit $Unit -Total $total -State @{
                show = 'Bad Buddy'; dramaId = 4540; baseUrl = 'https://kk.test'; subLangs = $Langs; maxEpisodeGB = $MaxGB; items = $Items }
        }
    }
    function script:Invoke-Worker {
        param([string]$Id)
        InModuleScope DlScripts -Parameters @{ Id = $Id } {
            $job = Get-DlJobRecord -Id $Id
            $outcome = Invoke-DlTvJob -Job $job
            @{ Job = $job; Outcome = $outcome }
        }
    }
}

Describe 'Invoke-DlTvJob' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Folder = Join-Path $script:Root 'Bad Buddy'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        Mock -ModuleName DlScripts Get-KissKHStreamUrl {
            if ($EpisodeId -eq 903) { return $null }
            if ($EpisodeId -eq 905) { return "https://cdn.test/$EpisodeId/index.m3u8" }
            "https://cdn.test/$EpisodeId.mp4"
        }
        Mock -ModuleName DlScripts Save-DlHttpFile {
            if ($Uri -like '*/902.mp4') { throw 'HTTP 500' }
            [System.IO.Directory]::CreateDirectory((Split-Path $Path)) | Out-Null
            [System.IO.File]::WriteAllBytes($Path, (New-Object byte[] 1000))
            if ($OnProgress) { & $OnProgress 500 1000; & $OnProgress 1000 1000 }
            [pscustomobject]@{ Path = $Path; Bytes = 1000; Resumed = $false }
        }
        Mock -ModuleName DlScripts Save-DlHlsStream {
            [System.IO.File]::WriteAllBytes($Path, (New-Object byte[] 2000))
            if ($OnProgress) { & $OnProgress 2000 0 }
            [pscustomobject]@{ Path = $Path; Bytes = 2000 }
        }
        Mock -ModuleName DlScripts ConvertTo-DlMp4 { $mp4 = [System.IO.Path]::ChangeExtension($Path, '.mp4'); Move-Item -LiteralPath $Path -Destination $mp4; $mp4 }
        Mock -ModuleName DlScripts Get-KissKHSubtitleTrack { @([pscustomobject]@{ land = 'en'; src = 'https://cdn.test/s.srt' }, [pscustomobject]@{ land = 'ar'; src = 'https://cdn.test/s.txt1' }) }
        Mock -ModuleName DlScripts Get-KissKHSubtitle { "1`n00:00:01,000 --> 00:00:02,000`nHello from $($Track.land)`n" }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'downloads every episode, writes the .srt beside it, reports progress and counts each episode once' {
        $job = New-TvJob @((New-Item2 1), (New-Item2 2 -Size 1000), (New-Item2 4)) $script:Folder
        Mock -ModuleName DlScripts Save-DlHttpFile {
            [System.IO.Directory]::CreateDirectory((Split-Path $Path)) | Out-Null
            [System.IO.File]::WriteAllBytes($Path, (New-Object byte[] 1000))
            if ($OnProgress) { & $OnProgress 500 1000; & $OnProgress 1000 1000 }
            [pscustomobject]@{ Path = $Path; Bytes = 1000; Resumed = $false }
        }
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        $run.Outcome.Message | Should -Be "3 episodes in $($script:Folder)"
        foreach ($n in 1, 2, 4) {
            Test-Path -LiteralPath (Join-Path $script:Folder ('Bad Buddy S01E{0:D2}.mp4' -f $n)) | Should -BeTrue
            [System.IO.File]::ReadAllText((Join-Path $script:Folder ('Bad Buddy S01E{0:D2}.en.srt' -f $n))) | Should -BeLike '*Hello from en*'
        }
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E01.ar.srt') | Should -BeFalse
        $run.Job.progress.done | Should -Be 3000
        $run.Job.progress.total | Should -Be 3000
        $run.Job.progress.current | Should -Be ''
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'done', 'done')
        Should -Invoke -ModuleName DlScripts Save-DlHttpFile -Times 3 -Exactly
    }

    It 'sends the KissKH Referer and the cap to the HLS download and remuxes the result' {
        $job = New-TvJob @(, (New-Item2 5 -Size 2000)) $script:Folder -MaxGB 2
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        Should -Invoke -ModuleName DlScripts Save-DlHlsStream -Times 1 -Exactly -ParameterFilter {
            $Headers['Referer'] -eq 'https://kk.test/' -and $MaxBytes -eq 2147483648 -and $Path -like '*Bad Buddy S01E05.ts'
        }
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E05.mp4') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E05.ts') | Should -BeFalse
    }

    It 'records a failure, an unreleased episode and a bad download, carries on, and ends failed naming them' {
        $job = New-TvJob @((New-Item2 1), (New-Item2 2), (New-Item2 3), (New-Item2 6)) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'failed'
        $run.Outcome.Message | Should -Be '2 of 4 episodes failed: E02, E03'
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'failed', 'failed', 'done')
        $run.Job.state.items[1].error | Should -BeLike '*HTTP 500*'
        $run.Job.state.items[2].error | Should -Be 'not released yet'
        $run.Job.progress.done | Should -Be 2000
        $run.Job.progress.total | Should -Be 4000
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E06.mp4') | Should -BeTrue
        $saved = InModuleScope DlScripts -Parameters @{ Id = $job.id } { Get-DlJobRecord -Id $Id }
        $saved.state.items[1].status | Should -Be 'failed'
    }

    It 'resumes: skips done items and videos on disk, and recomputes the done bytes from them without double counting' {
        New-Item -ItemType Directory -Path $script:Folder -Force | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $script:Folder 'Bad Buddy S01E02.ts'), (New-Object byte[] 10))
        $job = New-TvJob @((New-Item2 1 -Status 'done'), (New-Item2 2), (New-Item2 4)) $script:Folder
        # A dead worker left stale progress behind: the bytes of an episode that never finished.
        InModuleScope DlScripts -Parameters @{ Id = $job.id } {
            $saved = Get-DlJobRecord -Id $Id
            $saved.progress.done = [long]2500
            Save-DlJob -Job $saved
        }
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        Should -Invoke -ModuleName DlScripts Save-DlHttpFile -Times 1 -Exactly
        Should -Invoke -ModuleName DlScripts Get-KissKHStreamUrl -Times 1 -Exactly
        $run.Job.progress.done | Should -Be 3000
        $run.Job.progress.done | Should -Be $run.Job.progress.total
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'done', 'done')
    }

    It 'aborts an episode past the size cap, removes its .part and goes on' {
        Mock -ModuleName DlScripts Save-DlHttpFile {
            if ($Uri -like '*/901.mp4') {
                [System.IO.Directory]::CreateDirectory((Split-Path $Path)) | Out-Null
                [System.IO.File]::WriteAllBytes("$Path.part", (New-Object byte[] 5000))
                & $OnProgress 5000 9000
            }
            [System.IO.File]::WriteAllBytes($Path, (New-Object byte[] 1000))
            [pscustomobject]@{ Path = $Path; Bytes = 1000; Resumed = $false }
        }
        $job = New-TvJob @((New-Item2 1), (New-Item2 4)) $script:Folder -MaxGB 0.000001
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'failed'
        $run.Outcome.Message | Should -Be '1 of 2 episodes failed: E01'
        $run.Job.state.items[0].error | Should -BeLike '*cap*'
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E01.mp4.part') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E04.mp4') | Should -BeTrue
    }

    It 'never fails an episode over its subtitles' {
        Mock -ModuleName DlScripts Get-KissKHSubtitle { throw 'cipher changed' }
        $job = New-TvJob @(, (New-Item2 1)) $script:Folder
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'completed'
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E01.mp4') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:Folder -Filter '*.srt').Count | Should -Be 0

        Mock -ModuleName DlScripts Get-KissKHSubtitleTrack { throw 'sub route down' }
        $again = New-TvJob @(, (New-Item2 4)) $script:Folder
        (Invoke-Worker $again.id).Outcome.Status | Should -Be 'completed'
    }

    It 'writes one .srt per wanted language and skips a language with no track' {
        $job = New-TvJob @(, (New-Item2 1)) $script:Folder -Langs @('en', 'ar', 'km')
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $script:Folder -Filter '*.srt' | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Bad Buddy S01E01.ar.srt', 'Bad Buddy S01E01.en.srt')
    }

    It 'counts finished episodes when the job has no byte total' {
        $job = New-TvJob @((New-Item2 1 -Size 0), (New-Item2 4 -Size 0)) $script:Folder -Unit items
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        $run.Job.progress.unit | Should -Be 'items'
        $run.Job.progress.done | Should -Be 2
        $run.Job.progress.total | Should -Be 2
    }
}

Describe 'Invoke-DlTvControl' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Folder = Join-Path $script:Root 'Bad [Buddy]'
        New-Item -ItemType Directory -Path $script:Folder | Out-Null
        Mock -ModuleName DlScripts Select-DlDestination { @{ Path = (Join-Path $script:Root "lib-$Media") } }
        $script:Touch = { param($Name) [System.IO.File]::WriteAllBytes((Join-Path $script:Folder $Name), [byte[]](1)); $Name }
        $script:Control = {
            param($Action)
            $items = @((New-Item2 1 -Status 'done'), (New-Item2 2), (New-Item2 3))
            $job = [pscustomobject]@{ destination = $script:Folder; state = [pscustomobject]@{ show = 'Bad [Buddy]'; items = $items } }
            InModuleScope DlScripts -Parameters @{ Job = $job; Action = $Action } { Invoke-DlTvControl -Job $Job -Action $Action }
        }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'removes the partial files of episodes not done and keeps every finished file' {
        $partial = 'Bad [Buddy] S01E02.mp4.part', 'Bad [Buddy] S01E02.ts.part', 'Bad [Buddy] S01E02.ts.piece0', 'Bad [Buddy] S01E02.ts.piece3.part', 'Bad [Buddy] S01E03.mp4.part'
        $kept = 'Bad [Buddy] S01E01.mp4', 'Bad [Buddy] S01E01.mp4.part', 'Bad [Buddy] S01E02.ts', 'Bad [Buddy] S01E02.en.srt', 'Bad [Buddy] S01E20.mp4.part', 'unrelated.part'
        foreach ($name in @($partial) + @($kept)) { & $script:Touch $name | Out-Null }
        & $script:Control 'remove'
        foreach ($name in $partial) { Test-Path -LiteralPath (Join-Path $script:Folder $name) | Should -BeFalse -Because $name }
        foreach ($name in $kept) { Test-Path -LiteralPath (Join-Path $script:Folder $name) | Should -BeTrue -Because $name }
    }

    It 'deletes nothing for check and pause' {
        & $script:Touch 'Bad [Buddy] S01E02.mp4.part' | Out-Null
        & $script:Control 'check'
        & $script:Control 'pause'
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad [Buddy] S01E02.mp4.part') | Should -BeTrue
    }

    It 'removes the show folder when nothing is left in it, inside a library root' {
        $script:Folder = Join-Path $script:Root 'lib-tv/Bad [Buddy]'
        New-Item -ItemType Directory -Path $script:Folder | Out-Null
        & $script:Touch 'Bad [Buddy] S01E02.mp4.part' | Out-Null
        & $script:Control 'remove'
        Test-Path -LiteralPath $script:Folder | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Root 'lib-tv') | Should -BeTrue
    }

    It 'copes with a destination that does not exist' {
        Remove-Item -LiteralPath $script:Folder -Recurse -Force
        { & $script:Control 'remove' } | Should -Not -Throw
    }
}
