BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
    # Encrypt like the site does, so decryption is tested against an independent path.
    function script:Protect-TestText {
        param([string]$Text, [string]$Key, [string]$Iv)
        $aes = [System.Security.Cryptography.Aes]::Create()
        $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'
        $aes.Key = [System.Text.Encoding]::UTF8.GetBytes($Key)
        $aes.IV = [System.Text.Encoding]::UTF8.GetBytes($Iv)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        return [Convert]::ToBase64String($aes.CreateEncryptor().TransformFinalBlock($bytes, 0, $bytes.Length))
    }
    $script:VideoGuid = '62f176f3bb1b5b8e70e39932ad34a0c7'
    $script:SubGuid = 'VgV52sWhwvBSf8BsM3BRY9weWiiCbtGp'
}

Describe 'kkey' {
    It 'hashes the video plaintext to the known value' {
        $plain = Invoke-Module 'Get-KissKHKkeyPlaintext' @{ EpisodeId = 84998; Guid = $script:VideoGuid }
        $plain | Should -Be '|9843552748|84998||mg3c3b04ba|2.8.10|62f176f3bb1b5b8e70e39932ad34a0c7|4830201|kisskh|kisskh|kisskh|kisskh|kisskh|kisskh|00|'
        $plain.Length | Should -Be 123
    }

    It 'hashes the subtitle plaintext to the known value' {
        Invoke-Module 'Get-KissKHKkeyPlaintext' @{ EpisodeId = 84998; Guid = $script:SubGuid } |
            Should -Be '|2757044353|84998||mg3c3b04ba|2.8.10|VgV52sWhwvBSf8BsM3BRY9weWiiCbtGp|4830201|kisskh|kisskh|kisskh|kisskh|kisskh|kisskh|00|'
    }

    It 'keeps the hash outside int32 range (only the shift truncates)' {
        $hash = Invoke-Module 'Get-KissKHHash' @{ Text = '|84998||mg3c3b04ba|2.8.10|62f176f3bb1b5b8e70e39932ad34a0c7|4830201|kisskh|kisskh|kisskh|kisskh|kisskh|kisskh|00|' }
        $hash | Should -BeGreaterThan ([int]::MaxValue)
    }

    It 'is 256 uppercase hex characters, and differs between video and subtitle keys and between episodes' {
        $video = Invoke-Module 'New-KissKHKkey' @{ EpisodeId = 84998; Guid = $script:VideoGuid }
        $video.Length | Should -Be 256
        $video | Should -MatchExactly '^[0-9A-F]{256}$'
        $video | Should -Not -Be (Invoke-Module 'New-KissKHKkey' @{ EpisodeId = 84998; Guid = $script:SubGuid })
        $video | Should -Not -Be (Invoke-Module 'New-KissKHKkey' @{ EpisodeId = 84999; Guid = $script:VideoGuid })
    }

    It 'builds key and IV bytes big-endian from the signed words' {
        $key = InModuleScope DlScripts { ConvertTo-KissKHWordBytes -Words $script:KISSKH_KKEY_KEY_WORDS }
        $iv = InModuleScope DlScripts { ConvertTo-KissKHWordBytes -Words $script:KISSKH_KKEY_IV_WORDS }
        (($key | ForEach-Object { $_.ToString('x2') }) -join '') | Should -Be '4f6bdaa39e2f8cb07f5e722d9edef314'
        (($iv | ForEach-Object { $_.ToString('x2') }) -join '') | Should -Be '01504af356e619cf2e42bba68c3f70f9'
    }
}

Describe 'stream response' {
    It 'reads the Video url' {
        Invoke-Module 'Get-KissKHVideoUrlFromJson' @{ Text = '{"Video":"https://x.example/a.mp4?sig=1","ThirdParty":""}' } | Should -Be 'https://x.example/a.mp4?sig=1'
    }
    It 'treats an empty Video as unreleased' {
        Invoke-Module 'Get-KissKHVideoUrlFromJson' @{ Text = '{"Video":""}' } | Should -BeNullOrEmpty
    }
    It 'treats a tickcounter placeholder as unreleased' {
        Invoke-Module 'Get-KissKHVideoUrlFromJson' @{ Text = '{"Video":"https://www.tickcounter.com/countdown/1"}' } | Should -BeNullOrEmpty
    }
}

Describe 'subtitle decryption' {
    BeforeAll {
        $script:Srt = "1`n00:00:01,000 --> 00:00:02,000`n{0}`n`n2`n00:00:03,000 --> 00:00:04,000`n{1}`n"
        function script:Convert-Sub {
            param([string]$Text, [string]$Extension)
            Invoke-Module 'ConvertFrom-KissKHSubtitle' @{ Text = $Text; Extension = $Extension }
        }
    }

    It 'picks the extension ignoring query and fragment' {
        Invoke-Module 'Get-KissKHSubtitleExtension' @{ Src = 'https://h/a/b.SRT?x=1.txt#f' } | Should -Be 'srt'
        Invoke-Module 'Get-KissKHSubtitleExtension' @{ Src = 'https://h/a/b.txt1?v=2' } | Should -Be 'txt1'
        Invoke-Module 'Get-KissKHSubtitleExtension' @{ Src = 'https://h/a/noext' } | Should -Be ''
    }

    It 'returns .srt untouched' {
        $text = "1`n00:00:01,000 --> 00:00:02,000`nplain`n"
        Convert-Sub $text 'srt' | Should -Be $text
    }

    It 'decrypts <ext> with its own key set' -ForEach @(
        @{ ext = 'txt'; key = '8056483646328763'; iv = '6852612370185273' }
        @{ ext = 'txt1'; key = 'AmSmZVcH93UQUezi'; iv = 'ReBKWW8cqdjPEnF6' }
        @{ ext = 'vtt'; key = 'sWODXX04QRTkHdlZ'; iv = '8pwhapJeC4hrS9hO' }
    ) {
        $encrypted = $script:Srt -f (Protect-TestText 'Hello there' $key $iv), (Protect-TestText 'Second cue' $key $iv)
        $out = Convert-Sub $encrypted $ext
        $out | Should -Match '00:00:01,000 --> 00:00:02,000\nHello there\n'
        $out | Should -Match '00:00:03,000 --> 00:00:04,000\nSecond cue\n'
    }

    It 'does not decrypt with the wrong extension keys' {
        $encrypted = $script:Srt -f (Protect-TestText 'Hello there' '8056483646328763' '6852612370185273'), 'x'
        Convert-Sub $encrypted 'txt1' | Should -Not -Match 'Hello there'
    }

    It 'keeps a multi-line cue and strips trailing NULs' {
        $cue = Protect-TestText "First line`nSecond line$([char]0)$([char]0)" 'sWODXX04QRTkHdlZ' '8pwhapJeC4hrS9hO'
        $out = Convert-Sub ($script:Srt -f $cue, $cue) 'vtt'
        $out | Should -Match 'First line\nSecond line\n'
        $out.Contains([string][char]0) | Should -BeFalse
    }

    It 'decrypts a cue whose ciphertext is split across lines' {
        $a = Protect-TestText 'Line A' 'sWODXX04QRTkHdlZ' '8pwhapJeC4hrS9hO'
        $b = Protect-TestText 'Line B' 'sWODXX04QRTkHdlZ' '8pwhapJeC4hrS9hO'
        Convert-Sub ($script:Srt -f "$a`n$b", $a) 'vtt' | Should -Match 'Line A\nLine B\n'
    }

    It 'leaves garbage text unchanged' {
        $out = Convert-Sub ($script:Srt -f 'this is not base64!', 'QUJD') 'txt'
        $out | Should -Match 'this is not base64!'
        $out | Should -Match 'QUJD'
    }

    It 'handles CRLF input and a BOM' {
        $cue = Protect-TestText 'Hi' '8056483646328763' '6852612370185273'
        $text = [string][char]0xFEFF + (($script:Srt -f $cue, $cue) -replace "`n", "`r`n")
        Convert-Sub $text 'txt' | Should -Match 'Hi\n'
    }
}

Describe 'the API calls' {
    BeforeEach {
        $script:Asked = @()
        Mock -ModuleName DlScripts Invoke-DlHttp {
            $script:Asked += [pscustomobject]@{ Uri = $Uri; Headers = $Headers }
            if ($Uri -like '*DramaList/Search*') { return (Get-DlFixture -Area kisskh -Name 'search-bad-buddy.json' -Raw) }
            if ($Uri -like '*DramaList/Drama/*') { return (Get-DlFixture -Area kisskh -Name 'drama-4540.json' -Raw) }
            if ($Uri -like '*DramaList/Episode/*') { return '{"Video":"https://cdn.test/a.mp4?sig=1"}' }
            return '[{"land":"en","src":"https://cdn.test/s.srt"},{"land":"ar","src":"https://cdn.test/s.txt1"}]'
        }
    }

    It 'searches with the query escaped, the Referer set and the 50 results parsed' {
        $results = @(InModuleScope DlScripts { Search-KissKH -Query 'bad buddy' -BaseUrl 'https://kk.test/' })
        $script:Asked[0].Uri | Should -Be 'https://kk.test/api/DramaList/Search?q=bad%20buddy&type=0'
        $script:Asked[0].Headers['Referer'] | Should -Be 'https://kk.test/'
        $results.Count | Should -Be 50
    }

    It 'returns an empty list for an empty search' {
        Mock -ModuleName DlScripts Invoke-DlHttp { Get-DlFixture -Area kisskh -Name 'search-empty.json' -Raw }
        @(InModuleScope DlScripts { Search-KissKH -Query 'zzz' }).Count | Should -Be 0
    }

    It 'reads a drama with its episodes' {
        $drama = InModuleScope DlScripts { Get-KissKHDrama -Id 4540 }
        $script:Asked[0].Uri | Should -Be 'https://kisskh.co/api/DramaList/Drama/4540?isq=false'
        $drama.title | Should -Be 'Bad Buddy'
        @($drama.episodes).Count | Should -Be 12
    }

    It 'signs the stream request with the kkey and returns the video url' {
        $url = InModuleScope DlScripts { Get-KissKHStreamUrl -EpisodeId 84998 }
        $url | Should -Be 'https://cdn.test/a.mp4?sig=1'
        $script:Asked[0].Uri | Should -Match '^https://kisskh\.co/api/DramaList/Episode/84998\.png\?err=false&ts=null&time=null&kkey=[0-9A-F]{256}$'
    }

    It 'lists the subtitle tracks with the subtitle kkey' {
        $tracks = @(InModuleScope DlScripts { Get-KissKHSubtitleTrack -EpisodeId 84998 })
        $tracks.Count | Should -Be 2
        $tracks[0].land | Should -Be 'en'
        $script:Asked[0].Uri | Should -Match '^https://kisskh\.co/api/Sub/84998\?kkey=[0-9A-F]{256}$'
    }

    It 'fetches a plain .srt track as is' {
        Mock -ModuleName DlScripts Invoke-DlHttp { "1`n00:00:01,000 --> 00:00:02,000`nplain`n" }
        $srt = InModuleScope DlScripts { Get-KissKHSubtitle -Track ([pscustomobject]@{ land = 'en'; src = 'https://cdn.test/s.srt' }) }
        $srt | Should -Match 'plain'
    }
}
