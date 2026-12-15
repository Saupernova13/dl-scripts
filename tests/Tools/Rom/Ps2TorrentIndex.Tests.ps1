BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $script:Root = New-DlTestRoot
    $script:Data = Join-Path $PSScriptRoot '../../../src/DlScripts/Tools/Rom/data'
}

AfterAll { Remove-DlTestRoot $script:Root }

Describe 'PS2 torrent index' {
    It 'indexes files in info-dictionary order with the v1 infohash, trackers de-duplicated' {
        InModuleScope DlScripts -Parameters @{ Root = $script:Root } {
            param($Root)
            $torrent = [ordered]@{
                announce = 'udp://a'; 'announce-list' = @(, @('udp://a', 'udp://b'))
                info = [ordered]@{
                    name = 'Archive'; 'piece length' = 16384; pieces = [byte[]](1..20)
                    files = @([ordered]@{ length = 7; path = @('Sony - PlayStation 2', 'Game (USA).zip') }, [ordered]@{ length = 9; path = @('x.zip') })
                }
            }
            $path = Join-Path $Root 't.torrent'
            [System.IO.File]::WriteAllBytes($path, (ConvertTo-DlBencode $torrent))
            $doc = ConvertTo-Ps2TorrentIndex -Bytes ([System.IO.File]::ReadAllBytes($path)) -SourceName 't.torrent'
            $doc.name | Should -Be 'Archive'
            $doc.infohash_v1 | Should -Match '^[0-9a-f]{40}$'
            $doc.meta_version | Should -BeNullOrEmpty
            @($doc.trackers) | Should -Be @('udp://a', 'udp://b')
            $doc.files[0].index | Should -Be 0
            $doc.files[0].path | Should -Be 'Archive/Sony - PlayStation 2/Game (USA).zip'
            $doc.files[1].index | Should -Be 1
            $doc.files[1].length | Should -Be 9

            Update-Ps2TorrentIndex -TorrentPath $path -IndexPath (Join-Path $Root 'i.json') | Should -Be 'built'
            Update-Ps2TorrentIndex -TorrentPath $path -IndexPath (Join-Path $Root 'i.json') | Should -Be 'current'
            Update-Ps2TorrentIndex -TorrentPath $path -IndexPath (Join-Path $Root 'i.json') -Force | Should -Be 'built'
        }
    }

    It 'indexes a single-file torrent as one entry' {
        InModuleScope DlScripts {
            $bytes = ConvertTo-DlBencode ([ordered]@{ info = [ordered]@{ name = 'one.iso'; length = 5; 'piece length' = 1; pieces = [byte[]](1..20) } })
            $doc = ConvertTo-Ps2TorrentIndex -Bytes $bytes -SourceName 'x'
            @($doc.files).Count | Should -Be 1
            $doc.files[0].path | Should -Be 'one.iso'
        }
    }

    It 'rebuilds when the cached index belongs to another torrent' {
        InModuleScope DlScripts -Parameters @{ Root = $script:Root } {
            param($Root)
            $one = ConvertTo-DlBencode ([ordered]@{ info = [ordered]@{ name = 'a.iso'; length = 5; 'piece length' = 1; pieces = [byte[]](1..20) } })
            $two = ConvertTo-DlBencode ([ordered]@{ info = [ordered]@{ name = 'b.iso'; length = 5; 'piece length' = 1; pieces = [byte[]](1..20) } })
            $pathOne = Join-Path $Root 'one.torrent'
            $pathTwo = Join-Path $Root 'two.torrent'
            [System.IO.File]::WriteAllBytes($pathOne, $one)
            [System.IO.File]::WriteAllBytes($pathTwo, $two)
            $index = Join-Path $Root 'cache/other.json'
            Update-Ps2TorrentIndex -TorrentPath $pathOne -IndexPath $index | Should -Be 'built'
            Update-Ps2TorrentIndex -TorrentPath $pathTwo -IndexPath $index | Should -Be 'built'
            (Get-Content -LiteralPath $index -Raw | ConvertFrom-Json).name | Should -Be 'b.iso'
        }
    }

    It 'keeps the index in the data root cache and the torrent beside the code' {
        InModuleScope DlScripts {
            Get-Ps2IndexPath | Should -Be (Join-Path (Join-Path (Get-DlDataRoot) 'cache') 'ps2-index.json')
            Get-Ps2TorrentPath | Should -Match 'ps2-redump\.torrent$'
        }
    }

    It 'indexes the bundled torrent' {
        $built = InModuleScope DlScripts -Parameters @{ Data = $script:Data } {
            param($Data)
            $doc = ConvertTo-Ps2TorrentIndex -Bytes ([System.IO.File]::ReadAllBytes((Join-Path $Data 'ps2-redump.torrent'))) -SourceName 'ps2-redump.torrent'
            [pscustomobject]@{ Count = @($doc.files).Count; Hash = $doc.infohash_v1; Ps2 = @($doc.files | Where-Object { $_.path -match '/Sony - PlayStation 2/' }).Count }
        }
        $built.Hash | Should -Match '^[0-9a-f]{40}$'
        $built.Count | Should -BeGreaterThan 1000
        $built.Ps2 | Should -BeGreaterThan 100
    }
}
