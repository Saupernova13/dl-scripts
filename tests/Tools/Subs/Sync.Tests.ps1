# The aligner against synthetic audio: speech placed where the cues say, with a known shift and
# speed change, plus noise. No ffmpeg and no real film are involved.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    # Nothing compiles at import; the engine appears on first use.
    $script:CompiledAtImport = [bool]('DlSubs.Aligner' -as [type])
    InModuleScope DlScripts { Initialize-SubsEngine }

    # Dialogue-like cues: 1-4 s long, 0.5-6 s apart, over a 90-minute film.
    function script:New-Cues {
        param([int]$Seed)
        $rng = New-Object Random $Seed
        $t = 30.0
        $cues = New-Object System.Collections.Generic.List[object]
        while ($t -lt 5400) {
            $len = 1 + 3 * $rng.NextDouble()
            $cues.Add([pscustomobject]@{ Start = $t; End = $t + $len; Text = 'x' })
            $t += $len + 0.5 + 5.5 * $rng.NextDouble()
        }
        $cues.ToArray()
    }

    # Speech windows as Get-SubsSpeechWindow returns them: speech fills most of each cue, mapped
    # to audio time by t_audio = Scale * t_sub + Offset.
    function script:New-Windows {
        param([object[]]$Cues, [double]$Scale, [double]$Offset, [int]$Seed)
        $rng = New-Object Random $Seed
        $dt = 0.01; $len = 180; $count = 8
        $starts = New-Object double[] $count
        $scores = New-Object 'double[][]' $count
        for ($w = 0; $w -lt $count; $w++) {
            $starts[$w] = 300 + (4300 - $len) * $w / ($count - 1)
            $n = [int]($len / $dt)
            $levels = New-Object float[] $n
            for ($i = 0; $i -lt $n; $i++) { $levels[$i] = [float](4 * $rng.NextDouble()) }
            foreach ($c in $Cues) {
                $a = $Scale * $c.Start + $Offset; $b = $Scale * ($c.Start + 0.8 * ($c.End - $c.Start)) + $Offset
                $i0 = [int][math]::Max(0, ($a - $starts[$w]) / $dt); $i1 = [int][math]::Min($n, ($b - $starts[$w]) / $dt)
                for ($i = $i0; $i -lt $i1; $i++) { $levels[$i] += [float](3 + 6 * $rng.NextDouble()) }
            }
            $scores[$w] = [DlSubs.Aligner]::SpeechScore($levels)
        }
        [pscustomobject]@{ Starts = $starts; Scores = $scores; Step = $dt }
    }

    function script:Measure-Sync {
        param([object[]]$Cues, $Windows)
        InModuleScope DlScripts -Parameters @{ Cues = $Cues; Windows = $Windows } { Measure-SubsSync -Cue $Cues -Window $Windows }
    }
}

Describe 'Initialize-SubsEngine' {
    It 'compiles the engine on first use, not when the module is imported, and only once' {
        $script:CompiledAtImport | Should -BeFalse
        ('DlSubs.Aligner' -as [type]) | Should -Not -BeNullOrEmpty
        { InModuleScope DlScripts { Initialize-SubsEngine } } | Should -Not -Throw
    }
}

Describe 'Measure-SubsSyncAuto' {
    BeforeEach {
        $script:Cue = New-Cues 1
        # The short windows past NoisyAfter hold no speech; the 10-minute ones always do.
        $script:NoisyAfter = [double]::MaxValue
        Mock -ModuleName DlScripts Read-SubsAudioLevel {
            $spoken = if ($Length -lt 500 -and $Start -gt $script:NoisyAfter) { @() } else { $script:Cue }
            , (New-DlTestSpeechLevel -Cue $spoken -Start $Start -Length $Length -Offset 2)
        }
        function script:Measure-Twice {
            param([object[]]$Cues)
            InModuleScope DlScripts -Parameters @{ Cue = $Cues } {
                $info = [pscustomobject]@{ Audio = @([pscustomobject]@{ channels = 2 }); Duration = 6000; Path = 'v.mkv' }
                $audio = [pscustomobject]@{ Info = $info; Ffmpeg = 'ffmpeg'; Short = (Get-SubsSpeechWindow -Info $info -Ffmpeg 'ffmpeg'); Long = $null }
                Measure-SubsSyncAuto -Cue $Cue -Audio $audio
                Measure-SubsSyncAuto -Cue $Cue -Audio $audio
            }
        }
    }

    It 'decodes the 600 s windows once when a strong match lacks support, and takes their verdict' {
        $script:NoisyAfter = 3500
        $results = @(Measure-Twice $script:Cue)
        $results.Ok | Should -Be @($true, $true)
        [math]::Abs($results[0].Offset - 2) | Should -BeLessThan 0.15
        Should -Invoke -ModuleName DlScripts Read-SubsAudioLevel -Times 8 -Exactly -ParameterFilter { $Length -eq 600 }
    }

    It 'never decodes more for a weak match' {
        $results = @(Measure-Twice (New-Cues 7))
        $results[0].Ok | Should -BeFalse
        Should -Invoke -ModuleName DlScripts Read-SubsAudioLevel -Times 0 -Exactly -ParameterFilter { $Length -eq 600 }
    }

    It 'never decodes more when the short check passes' {
        (@(Measure-Twice $script:Cue))[0].Ok | Should -BeTrue
        Should -Invoke -ModuleName DlScripts Read-SubsAudioLevel -Times 0 -Exactly -ParameterFilter { $Length -eq 600 }
    }
}

Describe 'Measure-SubsSync' {
    It 'recovers a plain shift of <offset> s' -ForEach @(@{ offset = 2.4 }, @{ offset = -37.5 }, @{ offset = 0 }) {
        $cues = New-Cues 1
        $w = New-Windows -Cues $cues -Scale 1 -Offset $offset -Seed 2
        $r = Measure-Sync -Cues $cues -Windows $w
        $r.Ok | Should -BeTrue
        $r.Offset | Should -BeGreaterThan ($offset - 0.15)
        $r.Offset | Should -BeLessThan ($offset + 0.15)
        $r.InSync | Should -Be ($offset -eq 0)
    }

    It 'recovers a PAL speed-up' {
        $cues = New-Cues 3
        $scale = 25 / 23.976
        $w = New-Windows -Cues $cues -Scale $scale -Offset -0.6 -Seed 4
        $r = Measure-Sync -Cues $cues -Windows $w
        $r.Ok | Should -BeTrue
        [math]::Abs($r.Scale - $scale) | Should -BeLessThan 0.0005
        # Check the mapping where it matters: at the start and the end of the film.
        foreach ($t in 300, 4500) { [math]::Abs(($r.Scale * $t + $r.Offset) - ($scale * $t - 0.6)) | Should -BeLessThan 0.2 }
    }

    It 'rejects the subtitles of a different film' {
        $w = New-Windows -Cues (New-Cues 5) -Scale 1 -Offset 0 -Seed 6
        (Measure-Sync -Cues (New-Cues 7) -Windows $w).Ok | Should -BeFalse
    }

    It 'rejects a subtitle that only fits the first half (a different cut)' {
        $cues = New-Cues 8
        $shifted = $cues | ForEach-Object {
            if ($_.Start -lt 2500) { $_ } else { [pscustomobject]@{ Start = $_.Start + 20; End = $_.End + 20; Text = 'x' } }
        }
        $w = New-Windows -Cues $shifted -Scale 1 -Offset 0 -Seed 9
        (Measure-Sync -Cues $cues -Windows $w).Ok | Should -BeFalse
    }
}

Describe 'Format-SubsSyncSummary' {
    It 'shows offset, speed, z and window support' {
        $sync = [pscustomobject]@{ Scale = 1.0427; Offset = -0.6; Z = 9.1; Support = 8; Informative = 8 }
        InModuleScope DlScripts -Parameters @{ Sync = $sync } { Format-SubsSyncSummary -Sync $Sync } | Should -Be '-0.60s, speed x1.0427, z 9.1, 8/8 windows'
    }
}

Describe 'Get-SubsVideoInfo' {
    It 'reads duration, frame rate, audio and subtitle streams from ffprobe, whatever tags are missing' {
        $json = '{"streams":[{"index":0,"codec_type":"video","r_frame_rate":"24000/1001"},{"index":1,"codec_type":"audio","channels":6,"channel_layout":"5.1"},' +
        '{"index":2,"codec_type":"subtitle","codec_name":"subrip","tags":{"language":"eng"},"disposition":{"forced":0}},{"index":3,"codec_type":"subtitle","codec_name":"ass"}],"format":{"duration":"5400.5"}}'
        $script:Json = $json
        Mock -ModuleName DlScripts Invoke-DlNativeTool { [pscustomobject]@{ ExitCode = 0; StdOut = $script:Json; StdErr = '' } }
        $info = InModuleScope DlScripts { Get-SubsVideoInfo -Path 'v.mkv' -Ffprobe 'ffprobe' }
        $info.Duration | Should -Be 5400.5
        $info.Fps | Should -BeGreaterThan 23.97
        $info.Fps | Should -BeLessThan 23.98
        @($info.Audio).Count | Should -Be 1
        @($info.Subtitles).Count | Should -Be 2
        $info.Subtitles[0].Language | Should -Be 'eng'
        $info.Subtitles[1].Language | Should -Be ''
        $info.Subtitles[1].Forced | Should -BeFalse
    }

    It 'gives nothing when ffprobe fails' {
        Mock -ModuleName DlScripts Invoke-DlNativeTool { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'x' } }
        InModuleScope DlScripts { Get-SubsVideoInfo -Path 'v.mkv' -Ffprobe 'ffprobe' } | Should -BeNullOrEmpty
    }
}

Describe 'Get-SubsSpeechWindow' {
    It 'gives nothing for a film without audio or under two minutes' {
        $info = [pscustomobject]@{ Audio = @(); Duration = 5400; Path = 'v' }
        InModuleScope DlScripts -Parameters @{ Info = $info } { Get-SubsSpeechWindow -Info $Info -Ffmpeg 'ffmpeg' } | Should -BeNullOrEmpty
        $short = [pscustomobject]@{ Audio = @([pscustomobject]@{ channels = 2 }); Duration = 60; Path = 'v' }
        InModuleScope DlScripts -Parameters @{ Info = $short } { Get-SubsSpeechWindow -Info $Info -Ffmpeg 'ffmpeg' } | Should -BeNullOrEmpty
    }
}

Describe 'Get-SubsCentreFilter' {
    It 'pans the centre channel for <layout> input' -ForEach @(
        @{ layout = '5.1'; channels = 6; want = 'c0=FC' }
        @{ layout = 'stereo'; channels = 2; want = 'c0=0.5*c0+0.5*c1' }
        @{ layout = 'mono'; channels = 1; want = 'c1=0*c0' }
    ) {
        $stream = [pscustomobject]@{ channel_layout = $layout; channels = $channels }
        InModuleScope DlScripts -Parameters @{ Stream = $stream } { Get-SubsCentreFilter -AudioStream $Stream } | Should -BeLike "*$want*highpass*lowpass*"
    }
}
