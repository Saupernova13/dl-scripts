# The aligner against synthetic audio: speech placed where the cues say, with a known
# shift and speed change, plus noise. No ffmpeg needed.
BeforeAll {
    . (Join-Path $PSScriptRoot '..\Srt.ps1')
    . (Join-Path $PSScriptRoot '..\Sync.ps1')

    # Dialogue-like cues: 1-4 s long, 0.5-6 s apart, over a 90-minute film.
    function New-Cues {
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

    # Speech windows as Get-DlSpeechWindows returns them: speech fills most of each cue,
    # mapped to audio time by t_audio = Scale * t_sub + Offset.
    function New-Windows {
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
}

Describe 'Measure-DlSubtitleSyncAuto' {
    BeforeEach {
        Mock Measure-DlSubtitleSync {
            if ($Windows.Tag -eq 'short') { [pscustomobject]@{ Ok = $script:shortOk; Z = $script:shortZ } }
            else { [pscustomobject]@{ Ok = $true; Z = 9; From = 'long' } }
        }
        Mock Get-DlSpeechWindows { [pscustomobject]@{ Tag = 'long' } }
        $script:shortOk = $false
        $cue = @([pscustomobject]@{ Start = 1; End = 2; Text = 'x' })
        $audio = [pscustomobject]@{ Info = 'i'; Ffmpeg = 'f'; Short = [pscustomobject]@{ Tag = 'short' }; Long = $null }
    }

    It 'decodes the 600 s windows once when a strong match (z <z>) lacks support' -ForEach @(@{ z = 9 }, @{ z = 6 }) {
        $script:shortZ = $z
        (Measure-DlSubtitleSyncAuto -Cues $cue -Audio $audio).From | Should -Be 'long'
        Measure-DlSubtitleSyncAuto -Cues $cue -Audio $audio | Out-Null
        Should -Invoke Get-DlSpeechWindows -Times 1 -Exactly -ParameterFilter { $Length -eq 600 }
    }

    It 'never decodes more for a weak match' {
        $script:shortZ = 4
        (Measure-DlSubtitleSyncAuto -Cues $cue -Audio $audio).Ok | Should -BeFalse
        Should -Invoke Get-DlSpeechWindows -Times 0 -Exactly
    }

    It 'never decodes more when the short check passes' {
        $script:shortZ = 9; $script:shortOk = $true
        (Measure-DlSubtitleSyncAuto -Cues $cue -Audio $audio).Ok | Should -BeTrue
        Should -Invoke Get-DlSpeechWindows -Times 0 -Exactly
    }
}

Describe 'Measure-DlSubtitleSync' {
    It 'recovers a plain shift of <offset> s' -ForEach @(@{ offset = 2.4 }, @{ offset = -37.5 }, @{ offset = 0 }) {
        $cues = New-Cues 1
        $w = New-Windows -Cues $cues -Scale 1 -Offset $offset -Seed 2
        $r = Measure-DlSubtitleSync -Cues $cues -Windows $w
        $r.Ok | Should -BeTrue
        $r.Offset | Should -BeGreaterThan ($offset - 0.15)
        $r.Offset | Should -BeLessThan ($offset + 0.15)
        $r.InSync | Should -Be ($offset -eq 0)
    }

    It 'recovers a PAL speed-up' {
        $cues = New-Cues 3
        $scale = 25 / 23.976
        $w = New-Windows -Cues $cues -Scale $scale -Offset -0.6 -Seed 4
        $r = Measure-DlSubtitleSync -Cues $cues -Windows $w
        $r.Ok | Should -BeTrue
        [math]::Abs($r.Scale - $scale) | Should -BeLessThan 0.0005
        # Check the mapping where it matters: at the start and the end of the film.
        foreach ($t in 300, 4500) { [math]::Abs(($r.Scale * $t + $r.Offset) - ($scale * $t - 0.6)) | Should -BeLessThan 0.2 }
    }

    It 'rejects the subtitles of a different film' {
        $w = New-Windows -Cues (New-Cues 5) -Scale 1 -Offset 0 -Seed 6
        $r = Measure-DlSubtitleSync -Cues (New-Cues 7) -Windows $w
        $r.Ok | Should -BeFalse
    }

    It 'rejects a subtitle that only fits the first half (a different cut)' {
        $cues = New-Cues 8
        $shifted = $cues | ForEach-Object {
            if ($_.Start -lt 2500) { $_ } else { [pscustomobject]@{ Start = $_.Start + 20; End = $_.End + 20; Text = 'x' } }
        }
        $w = New-Windows -Cues $shifted -Scale 1 -Offset 0 -Seed 9
        (Measure-DlSubtitleSync -Cues $cues -Windows $w).Ok | Should -BeFalse
    }
}
