# dl subs end to end: OpenSubtitles and YIFY Subtitles are the fake HTTP handler, ffprobe and the audio read are
# the mocked edges (synthetic speech where the cues are), and the matching and syncing are real.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $script:Levels = @{}
    # Dialogue-like cues: 1-4 s long, 0.5-6 s apart, over a 40-minute film.
    function script:New-Cues {
        param([int]$Seed)
        $random = New-Object System.Random $Seed
        $time = 30.0
        while ($time -lt 2400) {
            $length = 1 + 3 * $random.NextDouble()
            [pscustomobject]@{ Start = $time; End = $time + $length }
            $time += $length + 0.5 + 5.5 * $random.NextDouble()
        }
    }
    $script:Cues = @(New-Cues 1)
    $script:WrongCues = @(New-Cues 7)
    function script:ConvertTo-Stamp { param([double]$Seconds, [string]$Format) [TimeSpan]::FromMilliseconds([math]::Round($Seconds * 1000)).ToString($Format) }
    function script:New-SrtText {
        param([object[]]$Cue = $script:Cues, [double]$Shift = 0)
        $number = 0
        -join @(foreach ($c in $Cue) {
                $number++
                "$number`r`n$(ConvertTo-Stamp ($c.Start + $Shift) 'hh\:mm\:ss\,fff') --> $(ConvertTo-Stamp ($c.End + $Shift) 'hh\:mm\:ss\,fff')`r`nI do not know what you are talking about.`r`n`r`n"
            })
    }
    function script:New-AssText {
        "[Events]`r`nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text`r`n" + (-join @(foreach ($c in $script:Cues) {
                    "Dialogue: 0,$(ConvertTo-Stamp $c.Start 'h\:mm\:ss\.ff'),$(ConvertTo-Stamp $c.End 'h\:mm\:ss\.ff'),Default,,0,0,0,,I do not know what you are talking about.`r`n"
                }))
    }
    # When the first cue of an .srt starts, in seconds after the first cue of the film.
    function script:Get-Shift {
        param([string]$Path)
        $match = [regex]::Match([System.IO.File]::ReadAllText($Path), '(\d\d:\d\d:\d\d),(\d\d\d) -->')
        [TimeSpan]::Parse("$($match.Groups[1].Value).$($match.Groups[2].Value)").TotalSeconds - $script:Cues[0].Start
    }
    function script:ConvertTo-Gzip {
        param([string]$Text)
        $stream = New-Object System.IO.MemoryStream
        $gzip = New-Object System.IO.Compression.GZipStream $stream, ([System.IO.Compression.CompressionMode]::Compress)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $gzip.Write($bytes, 0, $bytes.Length)
        $gzip.Dispose()
        , $stream.ToArray()
    }
    function script:New-Row {
        param([string]$Id)
        @{ IDSubtitleFile = $Id; SubFormat = 'srt'; SubSumCD = '1'; MovieReleaseName = "Film.$Id"; SubDownloadsCnt = '5'
            SubDownloadLink = "https://dl.test/$Id.gz"; IDMovieImdb = '95705'; MovieKind = 'movie'; MovieName = 'Film'; MovieYear = '1988' }
    }
    # A fresh pair of sites. OpenSubtitles lists -Os (ids; those in -Wrong time another film); YIFY has one subtitle with -Yify.
    function script:Set-Site {
        param([string[]]$Os = @('a'), [string[]]$Wrong = @(), [switch]$Yify, [switch]$Refuse, [int]$SearchStatus = 200)
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('/search/moviehash-|/search/moviebytesize-|/search/query-other', (New-DlFakeResponse -Text '[]'))
        $script:Http.AddRoute('/search/query-film/', (New-DlFakeResponse -Json @(New-Row 'q') -Status $SearchStatus))
        $listed = @($Os | Where-Object { $_ } | ForEach-Object { New-Row $_ })
        $script:Http.AddRoute('/search/imdbid-95705/', (New-DlFakeResponse -Json $listed -Status $SearchStatus))
        foreach ($id in @($Os | Where-Object { $_ })) {
            $cues = if ($Wrong -contains $id) { $script:WrongCues } else { $script:Cues }
            $response = if ($Refuse) { New-DlFakeResponse -Status 404 -Text '<html>limit</html>' } else { New-DlFakeResponse -Bytes (ConvertTo-Gzip (New-SrtText -Cue $cues)) }
            $script:Http.AddRoute("^GET https://dl\.test/$id\.gz", $response)
        }
        $page = if ($Yify) { New-DlFakeResponse -Text (Get-DlFixture -Area yifysubs -Name 'movie-page.html' -Raw) } else { New-DlFakeResponse -Status 404 -Text 'x' }
        $script:Http.AddRoute('^GET https://yts-subs\.com/movie-imdb/', $page)
        if ($Yify) {
            $zip = Join-Path $script:Root 'yify.zip'
            if (-not (Test-Path -LiteralPath $zip)) { New-DlTestZip -Path $zip -Entries @{ 'film.srt' = (New-SrtText) } }
            $script:Http.AddRoute('^GET https://subtitles\.yts-subs\.com/subtitles/.+\.zip', (New-DlFakeResponse -Bytes ([System.IO.File]::ReadAllBytes($zip))))
        }
    }
    function script:Get-Asked { param([string]$Match) @($script:Http.GetRequests() | Where-Object { ([string]$_.Uri) -match $Match }) }
    # What ffprobe prints for a 40-minute film.
    function script:Set-Probe {
        param([switch]$NoAudio, [switch]$Embedded)
        $streams = @(@{ index = 0; codec_type = 'video'; r_frame_rate = '24/1' })
        if (-not $NoAudio) { $streams += @{ index = 1; codec_type = 'audio'; channels = 2 } }
        if ($Embedded) { $streams += @{ index = 2; codec_type = 'subtitle'; codec_name = 'subrip'; tags = @{ language = 'eng' } } }
        $script:Probe = [pscustomobject]@{ ExitCode = 0; StdOut = (ConvertTo-Json @{ streams = $streams; format = @{ duration = '2400' } } -Depth 5); StdErr = '' }
    }
    # The mocks every run needs: the two media tools are found, ffprobe answers, and the film's speech is where
    # the cues are, -AudioOffset seconds late.
    function script:Set-Edges {
        $tools = Join-Path $script:Root 'tools'
        New-Item -ItemType Directory -Path $tools -Force | Out-Null
        foreach ($name in 'ffmpeg.exe', 'ffprobe.exe') { [System.IO.File]::WriteAllBytes((Join-Path $tools $name), [byte[]](1)) }
        $script:AudioOffset = 2.0
        Set-Probe
        Mock -ModuleName DlScripts Get-DlKnownToolDirectory { Join-Path $script:Root 'tools' }
        Mock -ModuleName DlScripts Invoke-DlNativeTool { $script:Probe }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Mock -ModuleName DlScripts Read-SubsAudioLevel {
            $key = "$Start|$Length|$($script:AudioOffset)"
            if (-not $script:Levels[$key]) { $script:Levels[$key] = New-DlTestSpeechLevel -Cue $script:Cues -Start $Start -Length $Length -Offset $script:AudioOffset }
            , $script:Levels[$key]
        }
    }
    function script:New-BigFile {
        param([string]$Path)
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        $stream = [System.IO.File]::Create($Path)
        $stream.SetLength(51MB)
        $stream.Dispose()
    }
    function script:Invoke-Subs {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Path')) { $Arguments.Path = $script:Video }
        $Arguments.Path | Should -BeLike "$($script:Root)*"
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlSubs @Arguments }
    }
}

Describe 'Invoke-DlSubs' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        $folder = Join-Path $script:Root 'Film (1988)'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $script:Video = Join-Path $folder 'Film.mkv'
        [System.IO.File]::WriteAllBytes($script:Video, [byte[]](1, 2, 3))
        $script:Srt = Join-Path $folder 'Film.eng.srt'
        Set-Edges
        Set-Site
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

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
        $result.items[0].message | Should -Match '^Film\.a \(\+(1\.9|2\.0)\ds'
        [math]::Abs((Get-Shift $script:Srt) - 2) | Should -BeLessThan 0.15
        @(Get-Asked '^https://rest\.opensubtitles\.org/search/').Count | Should -BeGreaterThan 0
    }

    It 'searches for the language and IMDb id given, and names the file for the language' {
        $result = Invoke-Subs @{ Language = 'fre'; ImdbId = 'tt0095705' }
        @(Get-Asked '/search/imdbid-95705/sublanguageid-fre').Count | Should -Be 1
        @(Get-Asked '/search/query-').Count | Should -Be 0
        $result.paths[0] | Should -BeLike '*Film.fre.srt'
    }

    It 'says up to date, reading no audio, when the video has an embedded subtitle in the language' {
        Set-Probe -Embedded
        $result = Invoke-Subs
        $result.status | Should -Be 'upToDate'
        $result.items[0].message | Should -Be 'embedded subrip'
        Should -Invoke -ModuleName DlScripts Read-SubsAudioLevel -Times 0 -Exactly
    }

    It 'says up to date when a subtitle file is already beside the video, and fetches one anyway with --force' {
        [System.IO.File]::WriteAllText($script:Srt, (New-SrtText))
        (Invoke-Subs).status | Should -Be 'upToDate'
        @(Get-Asked '.').Count | Should -Be 0
        (Invoke-Subs @{ Force = $true }).status | Should -Be 'saved'
    }

    It 'tries on to the next candidate when one is not in sync, then reports notFound when none is' {
        Set-Site -Os 'a', 'b' -Wrong 'a', 'b'
        $result = Invoke-Subs
        $result.status | Should -Be 'notFound'
        $result.items[0].message | Should -BeLike 'none of 2 in sync: *'
        $result.items[0].message | Should -BeLike '*Film.a:*'
        $result.items[0].message | Should -BeLike '*Film.b:*'
        @(Get-Asked 'dl\.test').Count | Should -Be 2
        $script:Srt | Should -Not -Exist
    }

    It 'tries at most subs.maxTries candidates' {
        $ids = @(1..8 | ForEach-Object { "c$_" })
        Set-Site -Os $ids -Wrong $ids
        Invoke-Subs | Out-Null
        @(Get-Asked 'dl\.test').Count | Should -Be 5
    }

    It 'reports notFound when no source has a subtitle' {
        Set-Site -Os @()
        $result = Invoke-Subs
        $result.status | Should -Be 'notFound'
        $result.items[0].message | Should -BeLike 'no subtitles found (tt0095705)'
    }

    It 'falls back to YIFY Subtitles and takes its subtitle' {
        Set-Site -Os @() -Yify
        $result = Invoke-Subs
        $result.status | Should -Be 'saved'
        $result.items[0].message | Should -BeLike 'yify *'
        @(Get-Asked '^https://yts-subs\.com/movie-imdb/tt0095705').Count | Should -Be 1
        @(Get-Asked '^https://subtitles\.yts-subs\.com/subtitles/').Count | Should -Be 1
    }

    It 'stops downloading from OpenSubtitles once it refuses, remembers that, and carries on with YIFY' {
        Set-Site -Os 'a', 'b' -Refuse -Yify
        (Invoke-Subs).status | Should -Be 'saved'
        @(Get-Asked 'dl\.test').Count | Should -Be 1
        (Join-Path (Join-Path $env:DL_DATA_HOME 'state') 'opensubtitles-limit.txt') | Should -Exist
        (Invoke-Subs @{ Force = $true }).status | Should -Be 'saved'
        @(Get-Asked 'dl\.test').Count | Should -Be 1
        @(Get-Asked '\.zip').Count | Should -Be 2
    }

    It 'lists what it would try and writes and reads nothing' {
        Set-Site -Yify
        $result = Invoke-Subs @{ List = $true }
        $result.status | Should -Be 'listed'
        $result.items[0].status | Should -Be 'listed'
        $result.items[0].message | Should -BeLike 'would try 1 OpenSubtitles + 1 YIFY candidates*'
        @(Get-Asked 'dl\.test|\.zip').Count | Should -Be 0
        $script:Srt | Should -Not -Exist
        Should -Invoke -ModuleName DlScripts Read-SubsAudioLevel -Times 0 -Exactly
    }

    It 'lists notFound when there is nothing to try' {
        Set-Site -Os @()
        (Invoke-Subs @{ List = $true }).status | Should -Be 'notFound'
    }

    It 'fails the item when ffprobe cannot read the file, or there is no audio' {
        $script:Probe = [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'x' }
        $result = Invoke-Subs
        $result.status | Should -Be 'failed'
        $result.items[0].message | Should -Be 'ffprobe could not read the file'
        Set-Probe -NoAudio
        (Invoke-Subs).items[0].message | Should -Be 'no usable audio'
    }

    It 'fails the item, not the run, when a source fails' {
        Set-Site -SearchStatus 500
        $result = Invoke-Subs
        $result.status | Should -Be 'failed'
        $result.items[0].message | Should -BeLike '*500*'
    }

    It 'fails with an install hint when ffmpeg is missing' {
        Mock -ModuleName DlScripts Get-Command { } -ParameterFilter { $Name -contains 'ffmpeg' -or $Name -contains 'ffprobe' }
        Mock -ModuleName DlScripts Get-DlKnownToolDirectory { Join-Path $script:Root 'none' }
        $result = Invoke-Subs
        $result.status | Should -Be 'failed'
        $result.message | Should -BeLike "*'ffmpeg' was not found*"
    }

    It 'rejects a missing path, a bad language and --imdb-id for several videos as usage errors' {
        { Invoke-Subs @{ Path = (Join-Path $script:Root 'nope') } } | Should -Throw '*Not found*'
        { Invoke-Subs @{ Language = 'english' } } | Should -Throw '*three-letter*'
        $library = Join-Path $script:Root 'library'
        New-BigFile (Join-Path $library 'One.mkv')
        New-BigFile (Join-Path $library 'Two.mkv')
        { Invoke-Subs @{ Path = $library; ImdbId = 'tt1' } } | Should -Throw '*single video*'
    }

    It 'reports notFound for a folder without videos' {
        $empty = Join-Path $script:Root 'empty'
        New-Item -ItemType Directory -Path $empty | Out-Null
        (Invoke-Subs @{ Path = $empty }).status | Should -Be 'notFound'
    }

    Context 'with --check' {
        BeforeEach {
            # The file beside the video is two seconds early against the audio.
            $script:Old = New-SrtText
            [System.IO.File]::WriteAllText($script:Srt, $script:Old)
        }

        It 'leaves a subtitle that is in sync alone' {
            $script:AudioOffset = 0.0
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'upToDate'
            $result.items[0].message | Should -BeLike 'Film.eng.srt in sync*'
            [System.IO.File]::ReadAllText($script:Srt) | Should -Be $script:Old
        }

        It 'retimes one that is off in place, keeping the original as .orig' {
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'saved'
            $result.paths | Should -Be @($script:Srt)
            $result.items[0].message | Should -BeLike 'Film.eng.srt retimed*'
            [math]::Abs((Get-Shift $script:Srt) - 2) | Should -BeLessThan 0.15
            [System.IO.File]::ReadAllText("$($script:Srt).orig") | Should -Be $script:Old
        }

        It 'never writes into an .ass that is off, and fetches an .srt instead' {
            $ass = [System.IO.Path]::ChangeExtension($script:Srt, '.ass')
            $styled = New-AssText
            [System.IO.File]::WriteAllText($ass, $styled)
            Remove-Item -LiteralPath $script:Srt
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'saved'
            $result.paths | Should -Be @($script:Srt)
            [System.IO.File]::ReadAllText($ass) | Should -Be $styled
            "$ass.orig" | Should -Not -Exist
        }

        It 'fetches nothing for an .ass that is off when an .srt beside it is in sync' {
            $script:Old = New-SrtText -Shift 2
            [System.IO.File]::WriteAllText($script:Srt, $script:Old)
            [System.IO.File]::WriteAllText([System.IO.Path]::ChangeExtension($script:Srt, '.ass'), (New-AssText))
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'upToDate'
            $result.items[0].message | Should -BeLike '*Film.eng.ass not in sync, left as it is*'
            $result.items[0].message | Should -BeLike '*Film.eng.srt in sync*'
            @(Get-Asked '.').Count | Should -Be 0
            [System.IO.File]::ReadAllText($script:Srt) | Should -Be $script:Old
        }

        It 'with --list only says it would retime' {
            $result = Invoke-Subs @{ Check = $true; List = $true }
            $result.status | Should -Be 'listed'
            $result.items[0].message | Should -BeLike '*would be retimed*'
            [System.IO.File]::ReadAllText($script:Srt) | Should -Be $script:Old
            "$($script:Srt).orig" | Should -Not -Exist
        }

        It 'fetches a replacement for one that cannot be verified' {
            [System.IO.File]::WriteAllText($script:Srt, (New-SrtText -Cue $script:WrongCues))
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'saved'
            $result.items[0].message | Should -BeLike 'Film.a*'
            @(Get-Asked 'dl\.test').Count | Should -Be 1
        }

        It 'keeps an unverified file when an embedded subtitle covers the film' {
            [System.IO.File]::WriteAllText($script:Srt, (New-SrtText -Cue $script:WrongCues))
            Set-Probe -Embedded
            $result = Invoke-Subs @{ Check = $true }
            $result.status | Should -Be 'upToDate'
            $result.items[0].message | Should -BeLike 'embedded subrip; Film.eng.srt unverified*'
            @(Get-Asked '.').Count | Should -Be 0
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
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        $script:Library = Join-Path $script:Root 'library'
        New-BigFile (Join-Path $script:Library 'Film (1988)/One.mkv')
        New-BigFile (Join-Path $script:Library 'Other (1990)/Two.mkv')
        Set-Edges
        Set-Site
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'returns one result with an item per video, saved when any saved' {
        $result = Invoke-Subs @{ Path = $script:Library }
        $result.status | Should -Be 'saved'
        @($result.items).Count | Should -Be 2
        $result.items.status | Should -Be @('saved', 'notFound')
        @($result.paths).Count | Should -Be 1
        $result.paths[0] | Should -BeLike '*One.eng.srt'
        $result.message | Should -Be '1 notFound, 1 saved'
        (InModuleScope DlScripts { Get-DlExitCode -Result ([pscustomobject]@{ status = 'saved' }) }) | Should -Be 0
    }
}
