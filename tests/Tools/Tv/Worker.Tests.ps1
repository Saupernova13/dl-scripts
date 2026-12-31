# The tv worker end to end: KissKH and the CDN are the fake HTTP handler, the files are real, and ffmpeg is the
# mocked native tool.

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
    # A fresh site: per episode id 900+n a video (903 is not released, 905 is HLS); -Video overrides an episode's answer.
    function script:Set-Site {
        param([hashtable]$Video = @{}, [int]$SubtitleStatus = 200, [int]$TrackStatus = 200)
        $script:Http = Use-DlFakeHttp
        foreach ($id in 901, 902, 903, 904, 905, 906) {
            $url = if ($id -eq 903) { '' } elseif ($id -eq 905) { 'https://cdn.test/905/index.m3u8' } else { "https://cdn.test/$id.mp4" }
            $script:Http.AddRoute("^GET https://kk\.test/api/DramaList/Episode/$id\.png", (New-DlFakeResponse -Json @{ Video = $url }))
            $tracks = @(@{ land = 'en'; src = "https://cdn.test/$id.en.srt" }, @{ land = 'ar'; src = "https://cdn.test/$id.ar.srt" })
            $script:Http.AddRoute("^GET https://kk\.test/api/Sub/$id\?", (New-DlFakeResponse -Json $tracks -Status $TrackStatus))
        }
        foreach ($id in $Video.Keys) { $script:Http.AddRoute("^GET https://cdn\.test/$id\.mp4", $Video[$id]) }
        $script:Http.AddRoute('^GET https://cdn\.test/\d+\.en\.srt', (New-DlFakeResponse -Text "1`n00:00:01,000 --> 00:00:02,000`nHello from en`n" -Status $SubtitleStatus))
        $script:Http.AddRoute('^GET https://cdn\.test/\d+\.ar\.srt', (New-DlFakeResponse -Text "1`n00:00:01,000 --> 00:00:02,000`nHello from ar`n" -Status $SubtitleStatus))
        $script:Http.AddRoute('^GET https://cdn\.test/905/index\.m3u8', (New-DlFakeResponse -Text "#EXTM3U`n#EXTINF:4,`nseg0.ts`n#EXTINF:4,`nseg1.ts`n#EXT-X-ENDLIST`n"))
        $script:Http.AddRoute('^GET https://cdn\.test/905/seg', (New-DlFakeResponse -Bytes (New-DlTestBytes -Length 1000)))
        $script:Http.AddRoute('^GET https://cdn\.test/902\.mp4', (New-DlFakeResponse -Status 404))
        $script:Http.AddRoute('^GET https://cdn\.test/\d+\.mp4', (New-DlFakeResponse -Bytes (New-DlTestBytes -Length 1000)))
    }
    function script:Get-Asked { param([string]$Match) @($script:Http.GetRequests() | Where-Object { ([string]$_.Uri) -match $Match }) }
}

Describe 'Invoke-DlTvJob' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Folder = Join-Path $script:Root 'Bad Buddy'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        # Videos are fetched on a session of their own.
        Mock -ModuleName DlScripts New-DlHttpClientHandler { $script:Http }
        # ffmpeg is found (on PATH, else here) and only its run is faked: it writes the output it is given.
        $tools = Join-Path $script:Root 'tools'
        New-Item -ItemType Directory -Path $tools -Force | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $tools 'ffmpeg.exe'), [byte[]](1))
        Mock -ModuleName DlScripts Get-DlKnownToolDirectory { Join-Path $script:Root 'tools' }
        Mock -ModuleName DlScripts Invoke-DlNativeTool {
            [System.IO.File]::WriteAllBytes($ArgumentList[-1], [byte[]](1, 2))
            [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
        }
        Set-Site
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'downloads every episode, writes the .srt beside it, reports progress and counts each episode once' {
        $job = New-TvJob @((New-Item2 1), (New-Item2 4), (New-Item2 6)) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        $run.Outcome.Message | Should -Be "3 episodes in $($script:Folder)"
        foreach ($n in 1, 4, 6) {
            Test-Path -LiteralPath (Join-Path $script:Folder ('Bad Buddy S01E{0:D2}.mp4' -f $n)) | Should -BeTrue
            [System.IO.File]::ReadAllText((Join-Path $script:Folder ('Bad Buddy S01E{0:D2}.en.srt' -f $n))) | Should -BeLike '*Hello from en*'
        }
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E01.ar.srt') | Should -BeFalse
        $run.Job.progress.done | Should -Be 3000
        $run.Job.progress.total | Should -Be 3000
        $run.Job.progress.current | Should -Be ''
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'done', 'done')
        @(Get-Asked '/\d+\.mp4$').Count | Should -Be 3
    }

    It 'sends the KissKH Referer on the HLS download and remuxes the result to .mp4' {
        $job = New-TvJob @(, (New-Item2 5 -Size 2000)) $script:Folder
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'completed'
        $segments = @(Get-Asked '/905/seg')
        $segments.Count | Should -Be 2
        $segments[0].Headers['Referer'] | Should -Be 'https://kk.test/'
        Should -Invoke -ModuleName DlScripts Invoke-DlNativeTool -Times 1 -Exactly -ParameterFilter { $ArgumentList -contains (Join-Path $script:Folder 'Bad Buddy S01E05.ts') }
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E05.mp4') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E05.ts') | Should -BeFalse
    }

    It 'records a failure, an unreleased episode and a bad download, carries on, and ends failed naming them' {
        $job = New-TvJob @((New-Item2 1), (New-Item2 2), (New-Item2 3), (New-Item2 6)) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'failed'
        $run.Outcome.Message | Should -Be '2 of 4 episodes failed: E02, E03'
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'failed', 'failed', 'done')
        $run.Job.state.items[1].error | Should -BeLike '*404*'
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
        @(Get-Asked '\.mp4$').Count | Should -Be 1
        @(Get-Asked '/api/DramaList/Episode/').Count | Should -Be 1
        $run.Job.progress.done | Should -Be 3000
        $run.Job.progress.done | Should -Be $run.Job.progress.total
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'done', 'done')
    }

    It 'aborts an episode past the size cap, file or HLS, removes its partial files and goes on' {
        Set-Site -Video @{ 901 = (New-DlFakeResponse -Bytes (New-DlTestBytes -Length 5000)) }
        # A cap of 1073 bytes: episode 1 is 5000, episode 5 is two 1000 byte segments, episode 4 fits.
        $job = New-TvJob @((New-Item2 1), (New-Item2 4), (New-Item2 5)) $script:Folder -MaxGB 0.000001
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'failed'
        $run.Outcome.Message | Should -Be '2 of 3 episodes failed: E01, E05'
        $run.Job.state.items[0].error | Should -BeLike '*cap*'
        @(Get-ChildItem -LiteralPath $script:Folder | Where-Object { $_.Name -match 'E0[15]' }) | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E04.mp4') | Should -BeTrue
    }

    It 'never fails an episode over its subtitles' {
        Set-Site -SubtitleStatus 404
        $job = New-TvJob @(, (New-Item2 1)) $script:Folder
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'completed'
        Test-Path -LiteralPath (Join-Path $script:Folder 'Bad Buddy S01E01.mp4') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:Folder -Filter '*.srt').Count | Should -Be 0

        Set-Site -TrackStatus 404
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
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-DlTestConfig @{ destinations = @{ tv = (Join-Path $script:Root 'lib-tv'); anime_series = (Join-Path $script:Root 'lib-anime') } }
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
