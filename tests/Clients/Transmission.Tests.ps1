# Tests for Clients/Transmission.ps1 against a fake server.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Add-Answer {
        param([string]$Route = '.', $Arguments = @{}, [string]$Result = 'success')
        $script:Http.AddRoute($Route, (New-DlFakeResponse -Json @{ result = $Result; arguments = $Arguments }))
    }
    function script:Get-Sent {
        $script:Http.GetRequests() | ForEach-Object { $_.Body | ConvertFrom-Json }
    }
}

Describe 'Transmission RPC' {
    BeforeEach {
        Set-DlModuleVariable -Name TRANSMISSION_SESSION_IDS -Value @{}
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        $script:Http = Use-DlFakeHttp
    }
    AfterEach { Reset-DlFakeHttp }

    It 'repeats a 409 with the session id it names, and remembers it' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Status 409 -Text 'x' -Headers @{ 'X-Transmission-Session-Id' = 'abc' }))
        Add-Answer
        InModuleScope DlScripts {
            Stop-TransmissionTorrent -BaseUrl 'http://ps5:9091' -Hash 'h'
            Start-TransmissionTorrent -BaseUrl 'http://ps5:9091' -Hash 'h'
        }
        $requests = @($script:Http.GetRequests())
        $requests.Count | Should -Be 3
        $requests[0].Uri | Should -Be 'http://ps5:9091/transmission/rpc'
        $requests[0].Headers.ContainsKey('X-Transmission-Session-Id') | Should -BeFalse
        $requests[1].Headers['X-Transmission-Session-Id'] | Should -Be 'abc'
        $requests[2].Headers['X-Transmission-Session-Id'] | Should -Be 'abc'
        @(Get-Sent)[2].method | Should -Be 'torrent-start-now'
    }

    It 'throws the result text of a failed call' {
        Add-Answer -Result 'invalid or corrupt torrent file'
        { InModuleScope DlScripts { Add-TransmissionTorrent -BaseUrl 'http://ps5:9091' -TorrentBytes ([byte[]](1)) -DownloadDir '/data/torrents' } } | Should -Throw '*corrupt torrent file*'
    }

    It 'adds paused and tells a new torrent from one already there' {
        $torrent = @{ hashString = 'h1'; name = 'n'; id = 1 }
        Add-Answer -Arguments @{ 'torrent-added' = $torrent }
        Add-Answer -Arguments @{ 'torrent-duplicate' = $torrent }
        $both = InModuleScope DlScripts {
            foreach ($i in 1, 2) { Add-TransmissionTorrent -BaseUrl 'http://ps5:9091' -TorrentBytes ([byte[]](1, 2, 3)) -DownloadDir '/data/torrents' }
        }
        $both[0].AlreadyPresent | Should -BeFalse
        $both[1].AlreadyPresent | Should -BeTrue
        $both[1].Hash | Should -Be 'h1'
        $sent = @(Get-Sent)[0].arguments
        $sent.metainfo | Should -Be 'AQID'
        $sent.paused | Should -BeTrue
        $sent.'download-dir' | Should -Be '/data/torrents'
    }

    It 'returns $null for a torrent that is gone' {
        Add-Answer -Arguments @{ torrents = @() }
        InModuleScope DlScripts { Get-TransmissionTorrent -BaseUrl 'http://ps5:9091' -Hash 'h' } | Should -BeNullOrEmpty
    }

    It 'does not fail a removal that gets no answer in time' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -TimeOut))
        { InModuleScope DlScripts { Remove-TransmissionTorrent -BaseUrl 'http://ps5:9091' -Hash 'h' } } | Should -Not -Throw
        @(Get-Sent)[0].arguments.'delete-local-data' | Should -BeTrue
    }
}
