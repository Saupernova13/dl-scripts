# Tests for Tools/Rom/RomQbit.ps1 - handing a torrent over and waiting for it. qBittorrent is a fake Web API;
# the clock is fake and each wait advances it, so the stall rules run for real and at once.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Wait-RomTorrent', 'Add-RomTorrent', 'Get-RomTorrentProbe'
    $script:Root = New-DlTestRoot
    InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
    Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' } }
    $global:QClock = @{ Now = [datetime]::UtcNow }
    Mock -ModuleName DlScripts Get-DlUtcNow { $global:QClock.Now }
    Mock -ModuleName DlScripts Wait-DlDelay { $global:QClock.Now = $global:QClock.Now.AddSeconds($Seconds) }

    function global:New-QInfo {
        param([string]$State = 'downloading', [double]$Progress = 0.5, [double]$Downloaded = 500)
        [pscustomobject]@{ hash = 'h'; state = $State; progress = $Progress; downloaded = $Downloaded; completed = $Downloaded
            size = 1000; dlspeed = 100; name = 'Game'; content_path = 'C:/stage/Game'; save_path = 'C:/stage' }
    }
}

AfterAll {
    Remove-Item function:global:New-QInfo -ErrorAction SilentlyContinue
    Remove-Variable QClock -Scope Global -ErrorAction SilentlyContinue
    Reset-DlFakeHttp
    Remove-DlTestRoot -Root $script:Root
}

Describe 'Wait-RomTorrent' {

    BeforeAll {
        # What qBittorrent lists from now on, one answer per request; the last one stays.
        function script:Add-Info {
            param([object[]]$Torrent = @(), [hashtable]$File = @{})
            Add-DlFakeQBittorrent -Handler $script:Http -Torrent $Torrent -File $File
        }
    }
    BeforeEach { $script:Http = Use-DlFakeHttp }

    It 'returns the torrent once progress is 1 and the state is a completed one' {
        Add-Info ((New-QInfo 'downloading' 0.5))
        Add-Info ((New-QInfo 'stalledUP' 1.0 1000))
        $info = Wait-RomTorrent -Hash 'h' -PollSec 0.01
        $info.content_path | Should -Be 'C:/stage/Game'
        $info.save_path | Should -Be 'C:/stage'
    }

    It 'accepts every completed state' {
        foreach ($state in 'uploading', 'stalledUP', 'queuedUP', 'forcedUP', 'pausedUP', 'stoppedUP', 'checkingUP') {
            $script:Http = Use-DlFakeHttp
            Add-Info ((New-QInfo $state 1.0 1000))
            (Wait-RomTorrent -Hash 'h' -PollSec 0.01).state | Should -Be $state
        }
    }

    It 'keeps waiting while progress is 1 but the state is still a download state' {
        Add-Info ((New-QInfo 'checkingDL' 1.0 1000))
        Add-Info ((New-QInfo 'uploading' 1.0 1000))
        (Wait-RomTorrent -Hash 'h' -PollSec 0.01).state | Should -Be 'uploading'
    }

    It 'throws, naming the state, on error and missingFiles' {
        Add-Info ((New-QInfo 'error' 0.2))
        { Wait-RomTorrent -Hash 'h' -PollSec 0.01 } | Should -Throw "*state 'error'*"
        $script:Http = Use-DlFakeHttp
        Add-Info ((New-QInfo 'missingFiles' 0.2))
        { Wait-RomTorrent -Hash 'h' -PollSec 0.01 } | Should -Throw "*state 'missingFiles'*"
    }

    It 'throws a clear error when the torrent disappears from qBittorrent' {
        Add-Info
        { Wait-RomTorrent -Hash 'h' -PollSec 0.01 } | Should -Throw '*no longer in qBittorrent*'
    }

    It 'fails as stalled when the byte count stops growing, and leaves the torrent alone' {
        Add-Info (New-QInfo 'downloading' 0.3 300)
        { Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3 } | Should -Throw 'stalled: no progress for*'
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
    }

    It 'does not count time spent queued or checking towards the stall timeout' {
        1..11 | ForEach-Object { Add-Info (New-QInfo 'queuedDL' 0.3 300) }
        Add-Info (New-QInfo 'uploading' 1.0 1000)
        (Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3).state | Should -Be 'uploading'
    }

    It 'says a paused torrent it does not own is paused when it stalls' {
        Add-Info (New-QInfo 'pausedDL' 0.3 300)
        { Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3 } | Should -Throw 'stalled: the torrent is paused in qBittorrent*'
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
    }

    It 'does not call a slowly growing download stalled' {
        1..9 | ForEach-Object { Add-Info (New-QInfo 'downloading' 0.3 (300 + $_)) }
        Add-Info (New-QInfo 'uploading' 1.0 1000)
        (Wait-RomTorrent -Hash 'h' -PollSec 0.2 -StallSec 0.3).state | Should -Be 'uploading'
    }

    It 'gives up at the overall timeout even while bytes keep coming' {
        1..100 | ForEach-Object { Add-Info (New-QInfo 'downloading' 0.3 (300 + $_)) }
        { Wait-RomTorrent -Hash 'h' -PollSec 0.05 -TimeoutSec 1 } | Should -Throw 'Timed out after 1s*'
    }

    It 'says so when qBittorrent cannot be reached' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Fault))
        { Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3 } | Should -Throw '*qBittorrent is not reachable*'
    }

    It 'starts a stopped torrent once when the job owns it' {
        Add-Info ((New-QInfo 'stoppedDL' 0.2 200))
        Add-Info ((New-QInfo 'stoppedDL' 0.2 200))
        Add-Info ((New-QInfo 'uploading' 1.0 1000))
        $null = Wait-RomTorrent -Hash 'h' -PollSec 0.01 -OwnsTorrent
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -Be 'start hashes=h'
    }

    It 'does not start a paused torrent it does not own' {
        Add-Info ((New-QInfo 'pausedDL' 0.2 200))
        Add-Info ((New-QInfo 'uploading' 1.0 1000))
        $null = Wait-RomTorrent -Hash 'h' -PollSec 0.01
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
    }

    It 'reports bytes, total and name to the progress callback' {
        Add-Info ((New-QInfo 'downloading' 0.5 500))
        Add-Info ((New-QInfo 'uploading' 1.0 1000))
        $global:QSeen = @()
        $null = Wait-RomTorrent -Hash 'h' -PollSec 0.01 -OnProgress { param($done, $total, $name) $global:QSeen += "$done/$total/$name" }
        $global:QSeen[0] | Should -Be '500/1000/Game'
        Remove-Variable QSeen -Scope Global
    }

    It 'waits for one file of a torrent by that file''s own progress' {
        foreach ($done in 0.4, 0.4, 1.0) {
            Add-Info (New-QInfo 'downloading' 0.01 10) @{ h = @(@{ name = 'a'; size = 100; progress = 0.0 }, @{ name = 'b'; size = 100; progress = $done }) }
        }
        $info = Wait-RomTorrent -Hash 'h' -FileIndex 1 -PollSec 0.01
        $info.hash | Should -Be 'h'
        @($script:Http.GetRequests() | Where-Object { $_.Uri -like '*/torrents/files*' }).Count | Should -Be 3
    }
}

Describe 'Add-RomTorrent' {

    BeforeAll {
        $script:TorrentFile = Join-Path $script:Root 'a.torrent'
        $info = [ordered]@{ name = 'x'; length = 5; 'piece length' = 1; pieces = [byte[]](1..20) }
        InModuleScope DlScripts -Parameters @{ Path = $script:TorrentFile; Info = $info } {
            param($Path, $Info)
            [System.IO.File]::WriteAllBytes($Path, (ConvertTo-DlBencode ([ordered]@{ info = $Info })))
        }
    }

    BeforeEach {
        $script:Http = Use-DlFakeHttp
        $script:Add = {
            param($JobId, [switch]$Stopped)
            Add-RomTorrent -TorrentPath $script:TorrentFile -SavePath (Join-Path $script:Root 'save') -JobId $JobId -Stopped:$Stopped
        }
        function script:Get-Added { @($script:Http.GetRequests() | Where-Object { $_.Uri -like '*/torrents/add' }) }
    }

    It 'never re-adds a torrent qBittorrent already has' {
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent @{ hash = 'x' }
        $added = & $script:Add 'j1'
        $added.AlreadyPresent | Should -BeTrue
        $added.Hash | Should -Match '^[0-9a-f]{40}$'
        @(Get-Added).Count | Should -Be 0
    }

    It 'adds it tagged dl-rom and dl-rom-<job> with its own folder, then waits until qBittorrent lists it' {
        Add-DlFakeQBittorrent -Handler $script:Http
        Add-DlFakeQBittorrent -Handler $script:Http
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent @{ hash = 'x' }
        $added = & $script:Add 'j1'
        $added.AlreadyPresent | Should -BeFalse
        @(Get-Added).Count | Should -Be 1
        $body = @(Get-Added)[0].Body
        $body | Should -Match 'name="tags"\r\n\r\ndl-rom,dl-rom-j1\r\n'
        $body | Should -Match 'name="contentLayout"\r\n\r\nSubfolder\r\n'
        $body | Should -Not -Match 'name="stopped"'
        @($script:Http.GetRequests() | Where-Object { $_.Uri -like '*/torrents/info*' }).Count | Should -Be 3
    }

    It 'adds it stopped when asked' {
        Add-DlFakeQBittorrent -Handler $script:Http
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent @{ hash = 'x' }
        $null = & $script:Add 'j2' -Stopped
        @(Get-Added)[0].Body | Should -Match 'name="stopped"\r\n\r\ntrue'
    }

    It 'fails clearly when qBittorrent never registers the torrent' {
        Add-DlFakeQBittorrent -Handler $script:Http
        { & $script:Add 'j3' } | Should -Throw '*did not register*'
    }
}
