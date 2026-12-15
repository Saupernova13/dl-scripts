BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Bencode' {
    It 'decodes integers, strings, lists and dictionaries' {
        InModuleScope DlScripts {
            $bytes = [System.Text.Encoding]::ASCII.GetBytes('d1:ai-5e1:bl3:abci0ee1:cd1:xi1eee')
            $value = ConvertFrom-DlBencode -Bytes $bytes
            @($value.Keys) | Should -Be @('a', 'b', 'c')
            $value['a'] | Should -Be -5
            ConvertFrom-DlBencodeText $value['b'][0] | Should -Be 'abc'
            $value['b'][1] | Should -Be 0
            $value['c']['x'] | Should -Be 1
        }
    }

    It 'keeps empty containers and one-byte strings intact' {
        InModuleScope DlScripts {
            $value = ConvertFrom-DlBencode -Bytes ([System.Text.Encoding]::ASCII.GetBytes('d1:ale1:bde1:c1:xe'))
            @($value['a']).Count | Should -Be 0
            $value['b'].Count | Should -Be 0
            $value['c'].Length | Should -Be 1
        }
    }

    It 'round-trips through the encoder, sorting dictionary keys' {
        InModuleScope DlScripts {
            $bytes = ConvertTo-DlBencode ([ordered]@{ b = 'x'; a = @(1, 'yy', [byte[]](0, 255)); c = [ordered]@{} })
            [System.Text.Encoding]::ASCII.GetString((ConvertTo-DlBencode ([ordered]@{ b = 1; a = 2 }))) | Should -Be 'd1:ai2e1:bi1ee'
            $back = ConvertFrom-DlBencode -Bytes $bytes
            ConvertFrom-DlBencodeText $back['b'] | Should -Be 'x'
            $back['a'][0] | Should -Be 1
            ($back['a'][2] -join ',') | Should -Be '0,255'
        }
    }

    It 'refuses malformed input' {
        InModuleScope DlScripts {
            foreach ($bad in 'i12', 'l1:a', '5:ab', 'x', 'i1eXX', 'di1ei2ee') {
                { ConvertFrom-DlBencode -Bytes ([System.Text.Encoding]::ASCII.GetBytes($bad)) } | Should -Throw -Because $bad
            }
        }
    }

    It 'hashes the raw info bytes, whatever follows or precedes them' {
        InModuleScope DlScripts {
            $pieces = [byte[]](1..20)
            $info = [System.Text.Encoding]::ASCII.GetBytes('d6:lengthi5e4:name1:a12:piece lengthi16384e6:pieces20:') + $pieces + [byte[]][char]'e'
            $file = [System.Text.Encoding]::ASCII.GetBytes('d8:announce3:udp4:info') + $info + [byte[]][char]'e'
            $sha = [System.Security.Cryptography.SHA1]::Create()
            $expected = (($sha.ComputeHash($info) | ForEach-Object { $_.ToString('x2') }) -join '')
            Get-DlTorrentInfoHash -Bytes $file | Should -Be $expected
        }
    }

    It 'refuses a file that is not a torrent' {
        InModuleScope DlScripts {
            { Get-DlTorrentInfoHash -Bytes ([System.Text.Encoding]::ASCII.GetBytes('hello')) } | Should -Throw
            { Get-DlTorrentInfoHash -Bytes ([System.Text.Encoding]::ASCII.GetBytes('d3:fooi1ee')) } | Should -Throw '*no info*'
        }
    }
}
