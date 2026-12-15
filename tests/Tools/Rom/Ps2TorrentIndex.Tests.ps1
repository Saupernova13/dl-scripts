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

    It 'the committed index is exactly what the bundled torrent builds' {
        $built = InModuleScope DlScripts -Parameters @{ Data = $script:Data } {
            param($Data)
            $doc = ConvertTo-Ps2TorrentIndex -Bytes ([System.IO.File]::ReadAllBytes((Join-Path $Data 'ps2-redump.torrent'))) -SourceName 'ps2-redump.torrent'
            ConvertTo-Json -InputObject $doc -Depth 6 -Compress | ConvertFrom-Json
        }
        $committed = Get-Content -LiteralPath (Join-Path $script:Data 'ps2-index.json') -Raw | ConvertFrom-Json
        $built.infohash_v1 | Should -Be $committed.infohash_v1
        $built.name | Should -Be $committed.name
        @($built.trackers) | Should -Be @($committed.trackers)
        @($built.files).Count | Should -Be @($committed.files).Count
        $mismatch = 0
        for ($i = 0; $i -lt @($built.files).Count; $i++) {
            $a = $built.files[$i]; $b = $committed.files[$i]
            if ($a.index -ne $b.index -or $a.path -ne $b.path -or $a.length -ne $b.length) { $mismatch++ }
        }
        $mismatch | Should -Be 0
    }
}
