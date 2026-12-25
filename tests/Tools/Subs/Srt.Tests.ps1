BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'ConvertFrom-DlSrt' {
    It 'reads cues with and without index lines, dot milliseconds and multi-line text' {
        $text = "1`r`n00:00:01,500 --> 00:00:03,000`r`nHello there.`r`nSecond line.`r`n`r`n" +
        "00:01:02.25 --> 00:01:04.000`r`nNo index here.`r`n`r`n" +
        "3`n01:00:00,000 --> 01:00:01,000`n42`n"
        $cues = @(InModuleScope DlScripts -Parameters @{ Text = $text } { ConvertFrom-DlSrt -Text $Text })
        $cues.Count | Should -Be 3
        $cues[0].Start | Should -Be 1.5
        $cues[0].Text | Should -Be "Hello there.`nSecond line."
        $cues[1].Start | Should -Be 62.25
        $cues[2].Start | Should -Be 3600
        $cues[2].Text | Should -Be '42'
    }

    It 'reads .vtt stamps without hours' {
        $text = "WEBVTT`n`n00:01.500 --> 00:03.000 align:start`nHello.`n`n59:59.000 --> 1:00:01.000`nLate.`n"
        $cues = @(InModuleScope DlScripts -Parameters @{ Text = $text } { ConvertFrom-DlSubtitle -Text $Text })
        $cues.Start | Should -Be @(1.5, 3599)
        $cues.End | Should -Be @(3, 3601)
        $cues[0].Text | Should -Be 'Hello.'
    }
}

Describe 'ConvertFrom-DlSubtitle' {
    It 'reads the dialogue of an .ass or .ssa file without its styling, comments or drawings' {
        $text = "[Script Info]`r`nTitle: x`r`n`r`n[Events]`r`nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text`r`n" +
        "Dialogue: 0,0:00:01.50,0:00:03.00,Default,,0,0,0,,{\i1}Well, hello{\i0}\Nthere.`r`n" +
        "Comment: 0,0:00:04.00,0:00:05.00,Default,,0,0,0,,A note`r`n" +
        "Dialogue: 0,0:00:06.00,0:00:07.00,Sign,,0,0,0,,{\an7\p1}m 0 0 l 100 0`r`n" +
        "Dialogue: Marked=0,1:00:00.25,1:00:02.00,Default,Bob,0000,0000,0000,,Bye.`r`n"
        $cues = @(InModuleScope DlScripts -Parameters @{ Text = $text } { ConvertFrom-DlSubtitle -Text $Text })
        $cues.Text | Should -Be @("Well, hello`nthere.", 'Bye.')
        $cues[0].Start | Should -Be 1.5
        $cues[0].End | Should -Be 3
        $cues[1].Start | Should -Be 3600.25
    }
}

Describe 'Get-DlCleanCues' {
    It 'drops adverts and credits but keeps dialogue, sorted by start' {
        $cues = @(
            [pscustomobject]@{ Start = 5; End = 7; Text = 'Support us and become VIP member' }
            [pscustomobject]@{ Start = 1; End = 2; Text = 'Downloaded from YTS.MX' }
            [pscustomobject]@{ Start = 3; End = 4; Text = 'Subtitles by someone' }
            [pscustomobject]@{ Start = 9; End = 10; Text = 'You saved my bacon.' }
            [pscustomobject]@{ Start = 8; End = 8.5; Text = 'Listen to me!' }
        )
        $clean = @(InModuleScope DlScripts -Parameters @{ Cues = $cues } { Get-DlCleanCues -Cues $Cues })
        $clean.Text | Should -Be @('Listen to me!', 'You saved my bacon.')
    }
}

Describe 'ConvertTo-DlSrt' {
    It 'applies scale and offset and drops cues pushed before zero' {
        $cues = @(
            [pscustomobject]@{ Start = 0.5; End = 1; Text = 'gone' }
            [pscustomobject]@{ Start = 100; End = 102; Text = "two`nlines" }
        )
        $out = InModuleScope DlScripts -Parameters @{ Cues = $cues } { ConvertTo-DlSrt -Cues $Cues -Scale 1.5 -Offset -2 }
        $out | Should -Be "1`r`n00:02:28,000 --> 00:02:31,000`r`ntwo`r`nlines`r`n`r`n"
    }

    It 'round-trips through the parser' {
        $cues = @([pscustomobject]@{ Start = 3723.456; End = 3725; Text = 'Hi.' })
        $back = @(InModuleScope DlScripts -Parameters @{ Cues = $cues } { ConvertFrom-DlSrt -Text (ConvertTo-DlSrt -Cues $Cues) })
        $back[0].Start | Should -Be 3723.456
        $back[0].End | Should -Be 3725
    }
}

Describe 'ConvertFrom-DlSubtitleBytes' {
    It 'honours a UTF-8 BOM' {
        $bytes = [byte[]](0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::UTF8.GetBytes('caf' + [char]0xE9)
        InModuleScope DlScripts -Parameters @{ Bytes = $bytes } { ConvertFrom-DlSubtitleBytes -Bytes $Bytes } | Should -Be ('caf' + [char]0xE9)
    }
    It 'falls back to Windows-1252 when the bytes are not UTF-8' {
        InModuleScope DlScripts { ConvertFrom-DlSubtitleBytes -Bytes ([byte[]](0x63, 0x61, 0x66, 0xE9)) } | Should -Be ('caf' + [char]0xE9)
    }
    It 'reads UTF-16 with a BOM' {
        $bytes = [byte[]](0xFF, 0xFE) + [System.Text.Encoding]::Unicode.GetBytes('hello')
        InModuleScope DlScripts -Parameters @{ Bytes = $bytes } { ConvertFrom-DlSubtitleBytes -Bytes $Bytes } | Should -Be 'hello'
    }
}

Describe 'Get-DlEnglishScore' {
    It 'scores English dialogue high and other languages low' {
        $english = ('I do not know what you are talking about, and it is not my problem. ' * 6)
        $german = ('Ich weiss nicht, wovon du redest, und das ist nicht mein Problem. ' * 6)
        InModuleScope DlScripts -Parameters @{ Text = $english } { Get-DlEnglishScore -Text $Text } | Should -BeGreaterThan 0.2
        InModuleScope DlScripts -Parameters @{ Text = $german } { Get-DlEnglishScore -Text $Text } | Should -BeLessThan 0.1
    }
}
