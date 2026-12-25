# dl subs end to end with the clients and the sync engine mocked: no network, no ffmpeg, no real film.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-SrtBytes {
        $builder = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt 30; $i++) {
            $start = [TimeSpan]::FromSeconds(30 + $i * 60)
            [void]$builder.Append(("{0}`r`n{1:hh\:mm\:ss},000 --> {2:hh\:mm\:ss},000`r`nI do not know what you are talking about.`r`n`r`n" -f ($i + 1), $start, $start.Add([TimeSpan]::FromSeconds(2))))
        }
        , [System.Text.Encoding]::UTF8.GetBytes($builder.ToString())
    }
    function script:New-Sync {
        param([bool]$Ok = $true, [bool]$InSync = $false, [double]$Offset = 2.0)
        [pscustomobject]@{ Ok = $Ok; InSync = $InSync; Scale = 1.0; Offset = $Offset; Z = 9.0; Support = 8; Informative = 8; Residual = 0.1 }
    }
    function script:New-Candidate {
        param([string]$Id, [string]$Source = 'opensubtitles')
        [pscustomobject]@{ Id = $Id; Name = "Film.$Id"; Url = "https://example.test/$Id"; Source = $Source; Score = 5; ImdbId = '95705' }
    }
    function script:Invoke-Subs {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Path')) { $Arguments.Path = $script:Video }
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlSubs @Arguments }
    }
}

Describe 'Invoke-DlSubs' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $folder = Join-Path $script:Root 'Film (1988)'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $script:Video = Join-Path $folder 'Film.mkv'
        [System.IO.File]::WriteAllBytes($script:Video, [byte[]](1, 2, 3))
        $script:Srt = Join-Path $folder 'Film.eng.srt'
        $script:Info = [pscustomobject]@{ Path = $script:Video; Duration = 5400.0; Fps = 24.0; Audio = @([pscustomobject]@{ channels = 2 }); Subtitles = @() }
        $script:Sidecars = @()
        $script:Sync = New-Sync
        $script:OsCandidates = @((New-Candidate 'a'))
        $script:YifyCandidates = @()
        $script:Calls = @{ Find = $null; Os = @(); Yify = @(); YifyList = $null }
        $script:OsRefuses = $false
        Mock -ModuleName DlScripts Find-DlNativeTool { "/bin/$Name" }
        Mock -ModuleName DlScripts Get-SubsVideoInfo { $script:Info }
        Mock -ModuleName DlScripts Get-SubsSidecar { $script:Sidecars }
        Mock -ModuleName DlScripts Get-SubsSpeechWindow { [pscustomobject]@{ Starts = @(1); Scores = @(); Step = 0.01 } }
        Mock -ModuleName DlScripts Measure-SubsSyncAuto { $script:Sync }
        Mock -ModuleName DlScripts Find-OpenSubtitles {
            $script:Calls.Find = @{ Language = $Language; ImdbId = $ImdbId; BaseUrl = $BaseUrl; Duration = $Duration }
            [pscustomobject]@{ ImdbId = '95705'; Title = 'Film'; Year = 1988; Candidates = $script:OsCandidates }
        }
        Mock -ModuleName DlScripts Get-OpenSubtitlesBytes {
            $script:Calls.Os += $Candidate.Id
            if ($script:OsRefuses) { throw 'OpenSubtitles refused the download: HTTP 404 (usually the daily download limit)' }
            , (New-SrtBytes)
        }
        Mock -ModuleName DlScripts Get-YifySubsCandidate { $script:Calls.YifyList = @{ Imdb = $ImdbId; BaseUrl = $BaseUrl; DownloadUrl = $DownloadUrl }; $script:YifyCandidates }
        Mock -ModuleName DlScripts Get-YifySubsBytes { $script:Calls.Yify += $Candidate.Id; , (New-SrtBytes) }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is registered, takes the path from position 0, documents every parameter and has its config defaults' {
        (InModuleScope DlScripts { Get-DlCommand -Name 'subs' }).Function | Should -Be 'Invoke-DlSubs'
        $parameter = InModuleScope DlScripts { (Get-Command Invoke-DlSubs).Parameters['Path'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $parameter.Position | Should -Be 0
        $parameter.ValueFromRemainingArguments | Should -BeTrue
        $help = InModuleScope DlScripts { Get-Help Invoke-DlSubs -Full }
        foreach ($name in 'Path', 'Check', 'Force', 'ImdbId', 'Language', 'List') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
        $config = InModuleScope DlScripts { Get-DlConfig -Section 'subs' }
        $config.language | Should -Be 'eng'
        $config.maxTries | Should -Be 5
        $config.openSubtitlesUrl | Should -Be 'https://rest.opensubtitles.org'
    }

    It 'saves the first candidate that is in sync as video.language.srt, shifted by the measured offset' {
        $result = Invoke-Subs
        $result.status | Should -Be 'saved'
        $result.paths | Should -Be @($script:Srt)
        @($result.items).Count | Should -Be 1
        $result.items[0].status | Should -Be 'saved'
        $result.items[0].video | Should -Be $script:Video
        $result.items[0].label | Should -BeLike '[[]1] Film.mkv: saved - Film.a*'
        $result.items[0].message | Should -BeLike 'Film.a (+2.00s*'
        [System.IO.File]::ReadAllText($script:Srt) | Should -BeLike '*00:00:32,000 --> 00:00:34,000*'
        $script:Calls.Find.Language | Should -Be 'eng'
        $script:Calls.Find.BaseUrl | Should -Be 'https://rest.opensubtitles.org'
        $script:Calls.Find.Duration | Should -Be 5400
    }

    It 'passes the language and IMDb id on, and names the file for the language' {
        $result = Invoke-Subs @{ Language = 'fre'; ImdbId = 'tt0095705' }
        $script:Calls.Find.Language | Should -Be 'fre'
        $script:Calls.Find.ImdbId | Should -Be 'tt0095705'
        $result.paths[0] | Should -BeLike '*Film.fre.srt'
    }

    It 'says up to date, reading no audio, when the video has an embedded subtitle in the language' {
        $script:Info.Subtitles = @([pscustomobject]@{ Language = 'eng'; Codec = 'subrip'; Forced = $false })
        $result = Invoke-Subs
        $result.status | Should -Be 'upToDate'
        $result.items[0].message | Should -Be 'embedded subrip'
        Should -Invoke -ModuleName DlScripts Get-SubsSpeechWindow -Times 0 -Exactly
    }

    It 'says up to date when a subtitle file is already beside the video, and fetches one anyway with --force' {
        $script:Sidecars = @([pscustomobject]@{ File = [System.IO.FileInfo]$script:Srt; Cues = @() })
        (Invoke-Subs).status | Should -Be 'upToDate'
        $script:Calls.Os.Count | Should -Be 0
        (Invoke-Subs @{ Force = $true }).status | Should -Be 'saved'
    }

    It 'tries on to the next candidate when one is not in sync, then reports notFound when none is' {
        $script:OsCandidates = @((New-Candidate 'a'), (New-Candidate 'b'))
        $script:Sync = New-Sync -Ok $false
        $result = Invoke-Subs
        $result.status | Should -Be 'notFound'
        $result.items[0].message | Should -BeLike 'none of 2 in sync: Film.a*Film.b*'
        $script:Calls.Os | Should -Be @('a', 'b')
        $script:Srt | Should -Not -Exist
    }

    It 'tries at most subs.maxTries candidates' {
        $script:OsCandidates = @(1..8 | ForEach-Object { New-Candidate "c$_" })
        $script:Sync = New-Sync -Ok $false
        Invoke-Subs | Out-Null
        $script:Calls.Os.Count | Should -Be 5
    }

    It 'reports notFound when no source has a subtitle' {
        $script:OsCandidates = @()
        $result = Invoke-Subs
        $result.status | Should -Be 'notFound'
        $result.items[0].message | Should -BeLike 'no subtitles found (tt0095705)'
    }

    It 'falls back to YIFY Subtitles with the configured addresses, and takes its subtitle' {
        $script:OsCandidates = @()
        $script:YifyCandidates = @((New-Candidate 'y1' 'yify'))
        $result = Invoke-Subs
        $result.status | Should -Be 'saved'
        $result.items[0].message | Should -BeLike 'yify Film.y1*'
        $script:Calls.YifyList.BaseUrl | Should -Be 'https://yts-subs.com'
        $script:Calls.YifyList.DownloadUrl | Should -Be 'https://subtitles.yts-subs.com/subtitles'
    }

    It 'stops downloading from OpenSubtitles once it refuses, remembers that, and carries on with YIFY' {
        $script:OsRefuses = $true
        $script:OsCandidates = @((New-Candidate 'a'), (New-Candidate 'b'))
        $script:YifyCandidates = @((New-Candidate 'y1' 'yify'))
        $result = Invoke-Subs
        $result.status | Should -Be 'saved'
        $script:Calls.Os | Should -Be @('a')
        (Join-Path (Join-Path $env:DL_DATA_HOME 'state') 'opensubtitles-limit.txt') | Should -Exist
        $script:Calls.Os = @()
        Invoke-Subs @{ Force = $true } | Out-Null
        $script:Calls.Os.Count | Should -Be 0
        $script:Calls.Yify.Count | Should -Be 2
    }

    It 'lists what it would try and writes and reads nothing' {
        $script:YifyCandidates = @((New-Candidate 'y1' 'yify'))
        $result = Invoke-Subs @{ List = $true }
        $result.status | Should -Be 'listed'
        $result.items[0].status | Should -Be 'listed'
        $result.items[0].message | Should -BeLike 'would try 1 OpenSubtitles + 1 YIFY candidates*'
        $script:Calls.Os.Count | Should -Be 0
        $script:Calls.Yify.Count | Should -Be 0
        $script:Srt | Should -Not -Exist
        Should -Invoke -ModuleName DlScripts Get-SubsSpeechWindow -Times 0 -Exactly
    }

    It 'lists notFound when there is nothing to try' {
        $script:OsCandidates = @()
        (Invoke-Subs @{ List = $true }).status | Should -Be 'notFound'
    }

    It 'fails the item when ffprobe cannot read the file, or there is no audio' {
        $script:Info = $null
        $result = Invoke-Subs
        $result.status | Should -Be 'failed'
        $result.items[0].message | Should -Be 'ffprobe could not read the file'
        $script:Info = [pscustomobject]@{ Path = $script:Video; Duration = 5400.0; Fps = 24.0; Audio = @(); Subtitles = @() }
        Mock -ModuleName DlScripts Get-SubsSpeechWindow { $null }
        (Invoke-Subs).items[0].message | Should -Be 'no usable audio'
    }

    It 'fails the item, not the run, when a source throws' {
        Mock -ModuleName DlScripts Find-OpenSubtitles { throw 'search blew up' }
        $result = Invoke-Subs
        $result.status | Should -Be 'failed'
        $result.items[0].message | Should -Be 'search blew up'
    }

    It 'fails with an install hint when ffmpeg is missing' {
        Mock -ModuleName DlScripts Find-DlNativeTool { throw "'ffprobe' was not found. Install ffmpeg." }
        $result = Invoke-Subs
        $result.status | Should -Be 'failed'
        $result.message | Should -BeLike "*'ffprobe' was not found*"
    }

    It 'rejects a missing path, a bad language and --imdb-id for several videos as usage errors' {
        { Invoke-Subs @{ Path = (Join-Path $script:Root 'nope') } } | Should -Throw '*Not found*'
        { Invoke-Subs @{ Language = 'english' } } | Should -Throw '*three-letter*'
        Mock -ModuleName DlScripts Get-SubsVideo { @((Get-Item -LiteralPath $script:Video), (Get-Item -LiteralPath $script:Video)) }
        { Invoke-Subs @{ ImdbId = 'tt1' } } | Should -Throw '*single video*'
    }

    It 'reports notFound for a folder without videos' {
        $empty = Join-Path $script:Root 'empty'
        New-Item -ItemType Directory -Path $empty | Out-Null
        (Invoke-Subs @{ Path = $empty }).status | Should -Be 'notFound'
    }

    Context 'with --check' {
        BeforeEach {
            [System.IO.File]::WriteAllText($script:Srt, 'old')
            $cues = @([pscustomobject]@{ Start = 10.0; End = 12.0; Text = 'Hi.' })
            $script:Sidecars = @([pscustomobject]@{ File = [System.IO.FileInfo]$script:Srt; Cues = $cues })
        }

        It 'leaves a subtitle that is in sync alone' {
            $script:Sync = New-Sync -InSync $true -Offset 0.0
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'upToDate'
            $result.items[0].message | Should -BeLike 'Film.eng.srt in sync*'
            [System.IO.File]::ReadAllText($script:Srt) | Should -Be 'old'
        }

        It 'retimes one that is off in place, keeping the original as .orig' {
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'saved'
            $result.paths | Should -Be @($script:Srt)
            $result.items[0].message | Should -BeLike 'Film.eng.srt retimed*'
            [System.IO.File]::ReadAllText($script:Srt) | Should -BeLike '*00:00:12,000 --> 00:00:14,000*'
            [System.IO.File]::ReadAllText("$($script:Srt).orig") | Should -Be 'old'
        }

        It 'never writes into an .ass that is off, and fetches an .srt instead' {
            $ass = [System.IO.Path]::ChangeExtension($script:Srt, '.ass')
            [System.IO.File]::WriteAllText($ass, 'styled')
            Remove-Item -LiteralPath $script:Srt
            $script:Sidecars[0].File = [System.IO.FileInfo]$ass
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'saved'
            $result.paths | Should -Be @($script:Srt)
            [System.IO.File]::ReadAllText($ass) | Should -Be 'styled'
            "$ass.orig" | Should -Not -Exist
        }

        It 'fetches nothing for an .ass that is off when an .srt beside it is in sync' {
            $ass = [System.IO.Path]::ChangeExtension($script:Srt, '.ass')
            $script:Sidecars += [pscustomobject]@{ File = [System.IO.FileInfo]$ass; Cues = @([pscustomobject]@{ Start = 99.0; End = 100.0; Text = 'Hi.' }) }
            Mock -ModuleName DlScripts Measure-SubsSyncAuto { New-Sync -InSync ($Cue[0].Start -eq 10.0) }
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'upToDate'
            $result.items[0].message | Should -BeLike 'Film.eng.srt in sync*Film.eng.ass not in sync, left as it is*'
            $script:Calls.Os.Count | Should -Be 0
            [System.IO.File]::ReadAllText($script:Srt) | Should -Be 'old'
        }

        It 'with --list only says it would retime' {
            $result = Invoke-Subs @{ Check = $true; List = $true }
            $result.status | Should -Be 'listed'
            $result.items[0].message | Should -BeLike '*would be retimed*'
            [System.IO.File]::ReadAllText($script:Srt) | Should -Be 'old'
            "$($script:Srt).orig" | Should -Not -Exist
        }

        It 'fetches a replacement for one that cannot be verified' {
            $script:Calls.Sync = 0
            Mock -ModuleName DlScripts Measure-SubsSyncAuto {
                $script:Calls.Sync++
                if ($script:Calls.Sync -eq 1) { New-Sync -Ok $false } else { New-Sync }
            }
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'saved'
            $result.items[0].message | Should -BeLike 'Film.a*'
            $script:Calls.Os | Should -Be @('a')
        }

        It 'keeps an unverified file when an embedded subtitle covers the film' {
            $script:Sync = New-Sync -Ok $false
            $script:Info.Subtitles = @([pscustomobject]@{ Language = 'eng'; Codec = 'subrip'; Forced = $false })
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'upToDate'
            $result.items[0].message | Should -BeLike 'embedded subrip; Film.eng.srt unverified*'
            $script:Calls.Os.Count | Should -Be 0
        }
    }
}

Describe 'Get-SubsRunStatus' {
    It 'rolls the items up: <expected> for <statuses>' -ForEach @(
        @{ statuses = @('upToDate', 'saved', 'notFound', 'failed'); expected = 'saved' }
        @{ statuses = @('upToDate', 'notFound', 'failed'); expected = 'failed' }
        @{ statuses = @('upToDate', 'notFound'); expected = 'notFound' }
        @{ statuses = @('upToDate', 'upToDate'); expected = 'upToDate' }
        @{ statuses = @('upToDate', 'listed', 'notFound'); expected = 'listed' }
        @{ statuses = @(); expected = 'upToDate' }
    ) {
        $items = @($statuses | ForEach-Object { [pscustomobject]@{ status = $_ } })
        InModuleScope DlScripts -Parameters @{ Items = $items } { Get-SubsRunStatus -Item $Items } | Should -Be $expected
    }
}

Describe 'Invoke-DlSubs over several videos' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $script:Files = @('One.mkv', 'Two.mkv') | ForEach-Object {
            $path = Join-Path $script:Root $_
            [System.IO.File]::WriteAllBytes($path, [byte[]](1))
            Get-Item -LiteralPath $path
        }
        Mock -ModuleName DlScripts Get-SubsVideo { $script:Files }
        Mock -ModuleName DlScripts Find-DlNativeTool { $Name }
        Mock -ModuleName DlScripts Get-SubsDownloadLimitEnd { $null }
        Mock -ModuleName DlScripts Invoke-SubsVideo {
            if ($Video.Name -eq 'One.mkv') { [pscustomobject]@{ Status = 'saved'; Message = 'got it'; Paths = @('one.srt') } }
            else { [pscustomobject]@{ Status = 'notFound'; Message = 'nothing'; Paths = @() } }
        }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'returns one result with an item per video, saved when any saved' {
        $result = InModuleScope DlScripts -Parameters @{ Path = $script:Root } { Invoke-DlSubs -Path $Path }
        $result.status | Should -Be 'saved'
        @($result.items).Count | Should -Be 2
        $result.items.status | Should -Be @('saved', 'notFound')
        $result.paths | Should -Be @('one.srt')
        $result.message | Should -Be '1 notFound, 1 saved'
        (InModuleScope DlScripts { Get-DlExitCode -Result ([pscustomobject]@{ status = 'saved' }) }) | Should -Be 0
    }
}
