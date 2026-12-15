# Tests for Tools/Rom/RomQbit.ps1 - handing a torrent over and waiting for it. qBittorrent is mocked at the
# client functions; time is real but tiny (a few hundred milliseconds), so the stall rules run for real.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Wait-RomTorrent', 'Add-RomTorrent', 'Get-RomTorrentProbe'
    Mock -ModuleName DlScripts Write-DlLog { }
    Mock -ModuleName DlScripts Get-DlQBittorrentUrl { 'http://q' }
    Mock -ModuleName DlScripts Wait-DlDelay { Start-Sleep -Milliseconds 20 }

    function global:New-QInfo {
        param([string]$State = 'downloading', [double]$Progress = 0.5, [double]$Downloaded = 500)
        [pscustomobject]@{ hash = 'h'; state = $State; progress = $Progress; downloaded = $Downloaded; completed = $Downloaded
            size = 1000; dlspeed = 100; name = 'Game'; content_path = 'C:/stage/Game'; save_path = 'C:/stage' }
    }
}

AfterAll { Remove-Item function:global:New-QInfo -ErrorAction SilentlyContinue }

Describe 'Wait-RomTorrent' {

    BeforeEach {
        $global:QSeq = New-Object System.Collections.Queue
        $global:QLast = $null
        Mock -ModuleName DlScripts Get-QBittorrentTorrent {
            if ($global:QSeq.Count -gt 0) { $global:QLast = $global:QSeq.Dequeue() }
            if ($null -eq $global:QLast) { return @() }
            return @($global:QLast)
        }
        Mock -ModuleName DlScripts Start-QBittorrentTorrent { }
        Mock -ModuleName DlScripts Remove-QBittorrentTorrent { }
    }
    AfterAll { Remove-Variable QSeq, QLast, QCalls -Scope Global -ErrorAction SilentlyContinue }

    It 'returns the torrent once progress is 1 and the state is a completed one' {
        $global:QSeq.Enqueue((New-QInfo 'downloading' 0.5))
        $global:QSeq.Enqueue((New-QInfo 'stalledUP' 1.0 1000))
        $info = Wait-RomTorrent -Hash 'h' -PollSec 0.01
        $info.content_path | Should -Be 'C:/stage/Game'
        $info.save_path | Should -Be 'C:/stage'
    }

    It 'accepts every completed state' {
        foreach ($state in 'uploading', 'stalledUP', 'queuedUP', 'forcedUP', 'pausedUP', 'stoppedUP', 'checkingUP') {
            $global:QSeq.Clear(); $global:QLast = $null
            $global:QSeq.Enqueue((New-QInfo $state 1.0 1000))
            (Wait-RomTorrent -Hash 'h' -PollSec 0.01).state | Should -Be $state
        }
    }

    It 'keeps waiting while progress is 1 but the state is still a download state' {
        $global:QSeq.Enqueue((New-QInfo 'checkingDL' 1.0 1000))
        $global:QSeq.Enqueue((New-QInfo 'uploading' 1.0 1000))
        (Wait-RomTorrent -Hash 'h' -PollSec 0.01).state | Should -Be 'uploading'
    }

    It 'throws, naming the state, on error and missingFiles' {
        $global:QSeq.Enqueue((New-QInfo 'error' 0.2))
        { Wait-RomTorrent -Hash 'h' -PollSec 0.01 } | Should -Throw "*state 'error'*"
        $global:QSeq.Clear(); $global:QLast = $null
        $global:QSeq.Enqueue((New-QInfo 'missingFiles' 0.2))
        { Wait-RomTorrent -Hash 'h' -PollSec 0.01 } | Should -Throw "*state 'missingFiles'*"
    }

    It 'throws a clear error when the torrent disappears from qBittorrent' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @() }
        { Wait-RomTorrent -Hash 'h' -PollSec 0.01 } | Should -Throw '*no longer in qBittorrent*'
    }

    It 'fails as stalled when the byte count stops growing, and leaves the torrent alone' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @(New-QInfo 'downloading' 0.3 300) }
        { Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3 } | Should -Throw 'stalled: no progress for*'
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 0
    }

    It 'does not count time spent queued or checking towards the stall timeout' {
        $global:QCalls = 0
        Mock -ModuleName DlScripts Get-QBittorrentTorrent {
            $global:QCalls++
            if ($global:QCalls -ge 12) { return @(New-QInfo 'uploading' 1.0 1000) }
            return @(New-QInfo 'queuedDL' 0.3 300)
        }
        (Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3).state | Should -Be 'uploading'
    }

    It 'says a paused torrent it does not own is paused when it stalls' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @(New-QInfo 'pausedDL' 0.3 300) }
        { Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3 } | Should -Throw 'stalled: the torrent is paused in qBittorrent*'
        Should -Invoke -ModuleName DlScripts Start-QBittorrentTorrent -Times 0
    }

    It 'does not call a slowly growing download stalled' {
        $global:QCalls = 0
        Mock -ModuleName DlScripts Get-QBittorrentTorrent {
            $global:QCalls++
            if ($global:QCalls -ge 10) { return @(New-QInfo 'uploading' 1.0 1000) }
            return @(New-QInfo 'downloading' 0.3 (300 + $global:QCalls))
        }
        (Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3).state | Should -Be 'uploading'
    }

    It 'gives up at the overall timeout even while bytes keep coming' {
        $global:QCalls = 0
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { $global:QCalls++; @(New-QInfo 'downloading' 0.3 (300 + $global:QCalls)) }
        { Wait-RomTorrent -Hash 'h' -PollSec 0.05 -TimeoutSec 1 } | Should -Throw 'Timed out after 1s*'
    }

    It 'says so when qBittorrent cannot be reached' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { throw 'connection refused' }
        { Wait-RomTorrent -Hash 'h' -PollSec 0.05 -StallSec 0.3 } | Should -Throw '*qBittorrent is not reachable*'
    }

    It 'starts a stopped torrent once when the job owns it' {
        $global:QSeq.Enqueue((New-QInfo 'stoppedDL' 0.2 200))
        $global:QSeq.Enqueue((New-QInfo 'stoppedDL' 0.2 200))
        $global:QSeq.Enqueue((New-QInfo 'uploading' 1.0 1000))
        $null = Wait-RomTorrent -Hash 'h' -PollSec 0.01 -OwnsTorrent
        Should -Invoke -ModuleName DlScripts Start-QBittorrentTorrent -Times 1 -ParameterFilter { $Hash -eq 'h' }
    }

    It 'does not start a paused torrent it does not own' {
        $global:QSeq.Enqueue((New-QInfo 'pausedDL' 0.2 200))
        $global:QSeq.Enqueue((New-QInfo 'uploading' 1.0 1000))
        $null = Wait-RomTorrent -Hash 'h' -PollSec 0.01
        Should -Invoke -ModuleName DlScripts Start-QBittorrentTorrent -Times 0
    }

    It 'reports bytes, total and name to the progress callback' {
        $global:QSeq.Enqueue((New-QInfo 'downloading' 0.5 500))
        $global:QSeq.Enqueue((New-QInfo 'uploading' 1.0 1000))
        $global:QSeen = @()
        $null = Wait-RomTorrent -Hash 'h' -PollSec 0.01 -OnProgress { param($done, $total, $name) $global:QSeen += "$done/$total/$name" }
        $global:QSeen[0] | Should -Be '500/1000/Game'
        Remove-Variable QSeen -Scope Global
    }

    It 'waits for one file of a torrent by that file''s own progress' {
        $global:QCalls = 0
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @(New-QInfo 'downloading' 0.01 10) }
        Mock -ModuleName DlScripts Get-QBittorrentFile {
            $global:QCalls++
            @([pscustomobject]@{ name = 'a'; size = 100; progress = 0.0 }, [pscustomobject]@{ name = 'b'; size = 100; progress = $(if ($global:QCalls -ge 3) { 1.0 } else { 0.4 }) })
        }
        $info = Wait-RomTorrent -Hash 'h' -FileIndex 1 -PollSec 0.01
        $info.hash | Should -Be 'h'
        $global:QCalls | Should -BeGreaterOrEqual 3
    }
}

Describe 'Add-RomTorrent' {

    BeforeAll {
        $script:TorrentFile = Join-Path (New-DlTestRoot) 'a.torrent'
        $info = [ordered]@{ name = 'x'; length = 5; 'piece length' = 1; pieces = [byte[]](1..20) }
        InModuleScope DlScripts -Parameters @{ Path = $script:TorrentFile; Info = $info } {
            param($Path, $Info)
            [System.IO.File]::WriteAllBytes($Path, (ConvertTo-DlBencode ([ordered]@{ info = $Info })))
        }
    }

    It 'never re-adds a torrent qBittorrent already has' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @([pscustomobject]@{ hash = 'x' }) }
        Mock -ModuleName DlScripts Add-QBittorrentTorrent { }
        $added = Add-RomTorrent -TorrentPath $script:TorrentFile -SavePath (Join-Path (Split-Path $script:TorrentFile) 'save') -JobId 'j1'
        $added.AlreadyPresent | Should -BeTrue
        $added.Hash | Should -Match '^[0-9a-f]{40}$'
        Should -Invoke -ModuleName DlScripts Add-QBittorrentTorrent -Times 0
    }

    It 'adds it tagged dl-rom and dl-rom-<job> with its own folder, then waits until qBittorrent lists it' {
        $global:QCalls = 0
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { $global:QCalls++; if ($global:QCalls -ge 3) { @([pscustomobject]@{ hash = 'x' }) } else { @() } }
        Mock -ModuleName DlScripts Add-QBittorrentTorrent { }
        $added = Add-RomTorrent -TorrentPath $script:TorrentFile -SavePath (Join-Path (Split-Path $script:TorrentFile) 'save') -JobId 'j1'
        $added.AlreadyPresent | Should -BeFalse
        Should -Invoke -ModuleName DlScripts Add-QBittorrentTorrent -Times 1 -ParameterFilter {
            $Tags -eq 'dl-rom,dl-rom-j1' -and $ContentLayout -eq 'Subfolder' -and -not $Stopped -and $BaseUrl -eq 'http://q'
        }
    }

    It 'adds it stopped when asked' {
        $global:QCalls = 0
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { $global:QCalls++; if ($global:QCalls -ge 2) { @([pscustomobject]@{ hash = 'x' }) } else { @() } }
        Mock -ModuleName DlScripts Add-QBittorrentTorrent { }
        $null = Add-RomTorrent -TorrentPath $script:TorrentFile -SavePath (Join-Path (Split-Path $script:TorrentFile) 'save') -JobId 'j2' -Stopped
        Should -Invoke -ModuleName DlScripts Add-QBittorrentTorrent -Times 1 -ParameterFilter { $Stopped }
    }

    It 'fails clearly when qBittorrent never registers the torrent' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @() }
        Mock -ModuleName DlScripts Add-QBittorrentTorrent { }
        Mock -ModuleName DlScripts Get-DlUtcNow { [datetime]::UtcNow.AddMinutes(10) }
        { Add-RomTorrent -TorrentPath $script:TorrentFile -SavePath (Join-Path (Split-Path $script:TorrentFile) 'save') -JobId 'j3' } | Should -Throw '*did not register*'
    }
}
