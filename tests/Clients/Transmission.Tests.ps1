# Tests for Clients/Transmission.ps1. The one request primitive (Send-DlRequest) is mocked with real response objects.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-Answer {
        param([int]$Status = 200, [string]$Json = '{"result":"success","arguments":{}}', [string]$SessionId)
        $response = New-Object System.Net.Http.HttpResponseMessage -ArgumentList ([System.Net.HttpStatusCode]$Status)
        if ($SessionId) { [void]$response.Headers.TryAddWithoutValidation('X-Transmission-Session-Id', $SessionId) }
        $response.Content = New-Object System.Net.Http.StringContent -ArgumentList $Json
        return $response
    }
}

AfterAll { Remove-Variable TrAnswers, TrSent -Scope Global -ErrorAction SilentlyContinue }

Describe 'Transmission RPC' {
    BeforeEach {
        Set-DlModuleVariable -Name TRANSMISSION_SESSION_IDS -Value @{}
        $global:TrSent = New-Object System.Collections.ArrayList
        $global:TrAnswers = New-Object System.Collections.Queue
        Mock -ModuleName DlScripts Send-DlRequest {
            [void]$global:TrSent.Add(@{ Uri = $Uri; Body = ($Body | ConvertFrom-Json); Headers = $Headers.Clone() })
            $global:TrAnswers.Dequeue()
        }
    }

    It 'repeats a 409 with the session id it names, and remembers it' {
        $global:TrAnswers.Enqueue((New-Answer -Status 409 -Json 'x' -SessionId 'abc'))
        $global:TrAnswers.Enqueue((New-Answer))
        $global:TrAnswers.Enqueue((New-Answer))
        InModuleScope DlScripts {
            Stop-TransmissionTorrent -BaseUrl 'http://ps5:9091' -Hash 'h'
            Start-TransmissionTorrent -BaseUrl 'http://ps5:9091' -Hash 'h'
        }
        $global:TrSent.Count | Should -Be 3
        $global:TrSent[0].Uri | Should -Be 'http://ps5:9091/transmission/rpc'
        $global:TrSent[0].Headers.Count | Should -Be 0
        $global:TrSent[1].Headers['X-Transmission-Session-Id'] | Should -Be 'abc'
        $global:TrSent[2].Headers['X-Transmission-Session-Id'] | Should -Be 'abc'
        $global:TrSent[2].Body.method | Should -Be 'torrent-start-now'
    }

    It 'throws the result text of a failed call' {
        $global:TrAnswers.Enqueue((New-Answer -Json '{"result":"invalid or corrupt torrent file","arguments":{}}'))
        { InModuleScope DlScripts { Add-TransmissionTorrent -BaseUrl 'http://ps5:9091' -TorrentBytes ([byte[]](1)) -DownloadDir '/data/torrents' } } | Should -Throw '*corrupt torrent file*'
    }

    It 'adds paused and tells a new torrent from one already there' {
        $global:TrAnswers.Enqueue((New-Answer -Json '{"result":"success","arguments":{"torrent-added":{"hashString":"h1","name":"n","id":1}}}'))
        $global:TrAnswers.Enqueue((New-Answer -Json '{"result":"success","arguments":{"torrent-duplicate":{"hashString":"h1","name":"n","id":1}}}'))
        $both = InModuleScope DlScripts {
            foreach ($i in 1, 2) { Add-TransmissionTorrent -BaseUrl 'http://ps5:9091' -TorrentBytes ([byte[]](1, 2, 3)) -DownloadDir '/data/torrents' }
        }
        $both[0].AlreadyPresent | Should -BeFalse
        $both[1].AlreadyPresent | Should -BeTrue
        $both[1].Hash | Should -Be 'h1'
        $sent = $global:TrSent[0].Body.arguments
        $sent.metainfo | Should -Be 'AQID'
        $sent.paused | Should -BeTrue
        $sent.'download-dir' | Should -Be '/data/torrents'
    }

    It 'returns $null for a torrent that is gone' {
        $global:TrAnswers.Enqueue((New-Answer -Json '{"result":"success","arguments":{"torrents":[]}}'))
        InModuleScope DlScripts { Get-TransmissionTorrent -BaseUrl 'http://ps5:9091' -Hash 'h' } | Should -BeNullOrEmpty
    }

    It 'does not fail a removal that gets no answer in time' {
        Mock -ModuleName DlScripts Send-DlRequest { throw (New-Object System.TimeoutException -ArgumentList 'slow') }
        { InModuleScope DlScripts { Remove-TransmissionTorrent -BaseUrl 'http://ps5:9091' -Hash 'h' } } | Should -Not -Throw
    }
}
