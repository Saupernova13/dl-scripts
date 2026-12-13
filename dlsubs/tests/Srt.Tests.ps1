BeforeAll {
    . (Join-Path $PSScriptRoot '..\Srt.ps1')
}

Describe 'ConvertFrom-DlSrt' {
    It 'reads cues with and without index lines, dot milliseconds and multi-line text' {
        $text = "1`r`n00:00:01,500 --> 00:00:03,000`r`nHello there.`r`nSecond line.`r`n`r`n" +
                "00:01:02.25 --> 00:01:04.000`r`nNo index here.`r`n`r`n" +
                "3`n01:00:00,000 --> 01:00:01,000`n42`n"
        $cues = @(ConvertFrom-DlSrt $text)
        $cues.Count | Should -Be 3
        $cues[0].Start | Should -Be 1.5
        $cues[0].Text | Should -Be "Hello there.`nSecond line."
        $cues[1].Start | Should -Be 62.25
        $cues[2].Start | Should -Be 3600
        $cues[2].Text | Should -Be '42'
    }
}

Describe 'Get-DlCleanCues' {
    It 'drops adverts and credits but keeps dialogue' {
        $cues = @(
            [pscustomobject]@{ Start = 5; End = 7; Text = 'Support us and become VIP member' }
            [pscustomobject]@{ Start = 1; End = 2; Text = 'Downloaded from YTS.MX' }
            [pscustomobject]@{ Start = 3; End = 4; Text = 'Subtitles by someone' }
            [pscustomobject]@{ Start = 9; End = 10; Text = 'You saved my bacon.' }
            [pscustomobject]@{ Start = 8; End = 8.5; Text = 'Listen to me!' }
        )
        $clean = @(Get-DlCleanCues $cues)
        $clean.Text | Should -Be @('Listen to me!', 'You saved my bacon.')
    }
}

Describe 'ConvertTo-DlSrt' {
    It 'applies scale and offset and drops cues pushed before zero' {
        $cues = @(
            [pscustomobject]@{ Start = 0.5; End = 1; Text = 'gone' }
            [pscustomobject]@{ Start = 100; End = 102; Text = "two`nlines" }
        )
        $out = ConvertTo-DlSrt -Cues $cues -Scale 1.5 -Offset -2
        $out | Should -Be "1`r`n00:02:28,000 --> 00:02:31,000`r`ntwo`r`nlines`r`n`r`n"
    }

    It 'round-trips through the parser' {
        $cues = @([pscustomobject]@{ Start = 3723.456; End = 3725; Text = 'Hi.' })
        $back = @(ConvertFrom-DlSrt (ConvertTo-DlSrt -Cues $cues))
        $back[0].Start | Should -Be 3723.456
        $back[0].End | Should -Be 3725
    }
}

Describe 'ConvertFrom-DlSubtitleBytes' {
    It 'honours a UTF-8 BOM' {
        $bytes = [byte[]](0xEF, 0xBB, 0xBF) + [Text.Encoding]::UTF8.GetBytes('caf' + [char]0xE9)
        ConvertFrom-DlSubtitleBytes $bytes | Should -Be ('caf' + [char]0xE9)
    }
    It 'falls back to Windows-1252 when the bytes are not UTF-8' {
        ConvertFrom-DlSubtitleBytes ([byte[]](0x63, 0x61, 0x66, 0xE9)) | Should -Be ('caf' + [char]0xE9)
    }
    It 'reads UTF-16 with a BOM' {
        $bytes = [byte[]](0xFF, 0xFE) + [Text.Encoding]::Unicode.GetBytes('hello')
        ConvertFrom-DlSubtitleBytes $bytes | Should -Be 'hello'
    }
}

Describe 'Get-DlEnglishScore' {
    It 'scores English dialogue high and other languages low' {
        $en = ('I do not know what you are talking about, and it is not my problem. ' * 6)
        $de = ('Ich weiss nicht, wovon du redest, und das ist nicht mein Problem. ' * 6)
        Get-DlEnglishScore $en | Should -BeGreaterThan 0.2
        Get-DlEnglishScore $de | Should -BeLessThan 0.1
    }
}
