BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
    function script:Read-Playlist {
        param([string]$Name, [string]$BaseUri = 'https://cdn.test/v/index.m3u8')
        Invoke-Module 'Read-DlHlsMediaPlaylist' @{ Text = (Get-DlFixture -Area hls -Name $Name -Raw); BaseUri = $BaseUri }
    }
    function script:Read-Text {
        param([string]$Text, [string]$BaseUri = 'https://cdn.example/x.m3u8')
        Invoke-Module 'Read-DlHlsMediaPlaylist' @{ Text = $Text; BaseUri = $BaseUri }
    }
}

Describe 'Get-DlHlsBestVariant' {
    It 'picks the highest-bandwidth variant of a master playlist and resolves it' {
        Invoke-Module 'Get-DlHlsBestVariant' @{ Text = (Get-DlFixture -Area hls -Name 'master.m3u8' -Raw); BaseUri = 'https://cdn.example/a/b/master.m3u8' } |
            Should -Be 'https://cdn.example/a/hi/index.m3u8?t=1'
    }

    It 'returns null for a media playlist' {
        Invoke-Module 'Get-DlHlsBestVariant' @{ Text = "#EXTM3U`n#EXTINF:4,`nseg0.ts`n"; BaseUri = 'https://cdn.example/x.m3u8' } | Should -BeNullOrEmpty
    }
}

Describe 'Read-DlHlsMediaPlaylist' {
    It 'resolves relative, root-relative and absolute segment URIs and counts the media sequence' {
        $playlist = Read-Playlist 'segments-clear.m3u8' 'https://cdn.example/a/b/index.m3u8'
        $playlist.Segments.Count | Should -Be 3
        $playlist.Segments[0].Uri | Should -Be 'https://cdn.example/a/b/seg0.ts'
        $playlist.Segments[1].Uri | Should -Be 'https://cdn.example/root/seg1.ts'
        $playlist.Segments[2].Uri | Should -Be 'https://other.example/seg2.ts?x=1'
        $playlist.Segments[0].Sequence | Should -Be 7
        $playlist.Segments[2].Sequence | Should -Be 9
        $playlist.Map | Should -BeNullOrEmpty
    }

    It 'parses an AES-128 key with an explicit IV, EXT-X-MAP and METHOD=NONE ending the key' {
        $playlist = Read-Playlist 'segments-key-map.m3u8'
        $playlist.Map | Should -Be 'https://cdn.test/v/init.mp4'
        $playlist.Segments[0].Key.Uri | Should -Be 'https://cdn.test/v/keys/k1.bin'
        $playlist.Segments[0].Key.IvText | Should -Be '0x000102030405060708090A0B0C0D0E0F'
        $playlist.Segments[1].Key | Should -BeNullOrEmpty
    }

    It 'rejects unsupported encryption' {
        { Read-Text "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=`"k`"`nseg.ts" } | Should -Throw '*SAMPLE-AES*'
    }

    It 'parses explicit byte-range offsets' {
        $playlist = Read-Playlist 'ranges-single.m3u8'
        $playlist.Segments.Count | Should -Be 3
        $playlist.Segments[1].Range.Start | Should -Be 531288
        $playlist.Segments[1].Range.Length | Should -Be 1451360
        $playlist.Segments[1].Range.End | Should -Be (531288 + 1451360 - 1)
        Invoke-Module 'Get-DlHlsRangeHeader' @{ Range = $playlist.Segments[2].Range } | Should -Be 'bytes=1982648-3523119'
        Invoke-Module 'Get-DlHlsRangeHeader' @{ Range = $null } | Should -BeNullOrEmpty
    }

    It 'continues an implicit offset from the previous range of the same URI' {
        $playlist = Read-Text "#EXT-X-BYTERANGE:100@50`na.ts`n#EXT-X-BYTERANGE:200`na.ts`n#EXT-X-BYTERANGE:10`nb.ts`n#EXT-X-BYTERANGE:30`na.ts`n"
        $playlist.Segments[0].Range.Start | Should -Be 50
        $playlist.Segments[1].Range.Start | Should -Be 150
        $playlist.Segments[1].Range.End | Should -Be 349
        $playlist.Segments[2].Range.Start | Should -Be 0
        $playlist.Segments[3].Range.Start | Should -Be 350
    }

    It 'leaves segments without BYTERANGE as whole files' {
        $playlist = Read-Text "#EXTINF:4,`na.ts`n#EXT-X-BYTERANGE:5@0`nb.ts`n#EXTINF:4,`nc.ts`n"
        $playlist.Segments[0].Range | Should -BeNullOrEmpty
        $playlist.Segments[1].Range.Length | Should -Be 5
        $playlist.Segments[2].Range | Should -BeNullOrEmpty
    }
}

Describe 'Get-DlHlsIvBytes and ConvertFrom-DlHlsSegment' {
    It 'turns an explicit IV into 16 bytes' {
        $iv = Invoke-Module 'Get-DlHlsIvBytes' @{ IvText = '0x000102030405060708090A0B0C0D0E0F'; Sequence = 0 }
        $iv.Length | Should -Be 16
        (($iv | ForEach-Object { $_.ToString('x2') }) -join '') | Should -Be '000102030405060708090a0b0c0d0e0f'
    }

    It 'uses the media sequence as a big-endian IV when none is given' {
        $iv = Invoke-Module 'Get-DlHlsIvBytes' @{ IvText = $null; Sequence = 258 }
        $iv.Length | Should -Be 16
        (($iv | ForEach-Object { $_.ToString('x2') }) -join '') | Should -Be '00000000000000000000000000000102'
    }

    It 'decrypts a segment encrypted with the key and sequence IV' {
        $key = [byte[]](1..16)
        $iv = Invoke-Module 'Get-DlHlsIvBytes' @{ IvText = $null; Sequence = 5 }
        $data = [System.Text.Encoding]::ASCII.GetBytes('segment payload that is longer than one block')
        $aes = [System.Security.Cryptography.Aes]::Create()
        $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'; $aes.Key = $key; $aes.IV = $iv
        $cipher = $aes.CreateEncryptor().TransformFinalBlock($data, 0, $data.Length)
        $plain = Invoke-Module 'ConvertFrom-DlHlsSegment' @{ Data = $cipher; Key = $key; Vector = $iv }
        [System.Text.Encoding]::ASCII.GetString($plain) | Should -Be 'segment payload that is longer than one block'
    }
}

Describe 'Get-DlHlsWholeFile' {
    It 'finds one contiguous file and its length' {
        $files = @(Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Playlist 'ranges-single.m3u8') })
        $files.Count | Should -Be 1
        $files[0].Uri | Should -Be 'https://cdn.example/4659/Ep1_index0.ts'
        $files[0].Length | Should -Be 3523120
    }

    It 'finds two files, each a contiguous run from 0 (how KissKH serves a long episode)' {
        $files = @(Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Playlist 'ranges-two-files.m3u8') })
        $files.Count | Should -Be 2
        $files[0].Uri | Should -Be 'https://cdn.test/v/Ep1_index0.ts'
        $files[0].Length | Should -Be 300
        $files[1].Length | Should -Be 120
    }

    It 'is not whole files when ranges leave a gap or the first does not start at 0' {
        Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Playlist 'ranges-gap.m3u8') } | Should -BeNullOrEmpty
        Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Text "#EXT-X-BYTERANGE:10@5`na.ts`n") } | Should -BeNullOrEmpty
    }

    It 'rejects a URI that comes back after another one, and a second file that does not start at 0' {
        Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Text "#EXT-X-BYTERANGE:10@0`na.ts`n#EXT-X-BYTERANGE:10@0`nb.ts`n#EXT-X-BYTERANGE:10@10`na.ts`n") } | Should -BeNullOrEmpty
        Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Text "#EXT-X-BYTERANGE:10@0`na.ts`n#EXT-X-BYTERANGE:10@5`nb.ts`n") } | Should -BeNullOrEmpty
    }

    It 'is not whole files when mixed, encrypted, mapped, or any segment lacks a range' {
        Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Text "#EXT-X-KEY:METHOD=AES-128,URI=`"k`"`n#EXT-X-BYTERANGE:10@0`na.ts`n") } | Should -BeNullOrEmpty
        Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Text "#EXT-X-MAP:URI=`"i.mp4`"`n#EXT-X-BYTERANGE:10@0`na.ts`n") } | Should -BeNullOrEmpty
        Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Text "#EXT-X-BYTERANGE:10@0`na.ts`na.ts`n") } | Should -BeNullOrEmpty
        Invoke-Module 'Get-DlHlsWholeFile' @{ Playlist = (Read-Text '') } | Should -BeNullOrEmpty
    }
}
