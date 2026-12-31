# Tests for Tools/Rom/RomControl.ps1: dl pause and dl remove for rom jobs. The job store and folders are real
# (a temp data root); qBittorrent is a fake Web API.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    # A rom job as the control function sees it: saved, then read back (state is a PSCustomObject).
    function script:New-RomControlJob {
        param([hashtable]$State, [string]$Status = 'running')
        InModuleScope DlScripts -Parameters @{ State = $State; Status = $Status; Root = $script:Root } {
            $job = New-DlJob -Tool 'rom' -Title 'Game Title' -Destination (Join-Path $Root 'rom/switch') -Unit bytes -State $State
            $job.status = $Status
            Save-DlJob -Job $job
            Get-DlJobRecord -Id $job.id
        }
    }
    function script:Invoke-Control {
        param($Job, [string]$Action)
        InModuleScope DlScripts -Parameters @{ Job = $Job; Action = $Action } { Invoke-DlRomControl -Job $Job -Action $Action }
    }
}

Describe 'Invoke-DlRomControl' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Save = Join-Path $script:Root 'rom/.dl-rom-torrent/switch'
        New-Item -ItemType Directory -Path $script:Save -Force | Out-Null
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' }; destinations = @{ rom = (Join-Path $script:Root 'rom') } }
        InModuleScope DlScripts { Get-RomRoot } | Should -BeLike "$($script:Root)*"
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Http = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent @{ hash = ('a' * 40) }
        $script:OwnedState = { param($Owned = $true) @{ kind = 'telegram'; hash = ('a' * 40); owned = $Owned; savePath = $script:Save; step = 'downloading' } }
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is the control function the rom command registers' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'rom').Control }) | Should -Be 'Invoke-DlRomControl'
    }

    Context 'check' {
        It 'refuses while the ROM is being <Step>' -TestCases @(@{ Step = 'filing' }, @{ Step = 'steam-sync' }) {
            $state = & $script:OwnedState
            $state.step = $Step
            { Invoke-Control (New-RomControlJob $state) 'check' } | Should -Throw '*being installed, filed or added to Steam*'
        }

        It 'does not refuse a failed job that was left on the Steam step' {
            $state = & $script:OwnedState
            $state.step = 'steam-sync'
            { Invoke-Control (New-RomControlJob $state 'failed') 'check' } | Should -Not -Throw
        }

        It 'refuses a job with its own torrent while qBittorrent is not reachable' {
            $script:Http = Use-DlFakeHttp
            $script:Http.AddRoute('.', (New-DlFakeResponse -Fault))
            { Invoke-Control (New-RomControlJob (& $script:OwnedState)) 'check' } | Should -Throw '*not reachable*'
        }

        It 'does not need qBittorrent for a job that owns no torrent' {
            $script:Http = Use-DlFakeHttp
            { Invoke-Control (New-RomControlJob (& $script:OwnedState $false)) 'check' } | Should -Not -Throw
            { Invoke-Control (New-RomControlJob @{ kind = 'web'; step = 'downloading'; items = @() }) 'check' } | Should -Not -Throw
        }
    }

    Context 'pause' {
        It 'stops the torrent the job added' {
            Invoke-Control (New-RomControlJob (& $script:OwnedState)) 'pause'
            Get-DlFakeQBittorrentChange -Handler $script:Http | Should -Be "stop hashes=$('a' * 40)"
        }

        It 'never stops a torrent the user already had' {
            Invoke-Control (New-RomControlJob (& $script:OwnedState $false)) 'pause'
            Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
        }

        It 'does nothing for a web job, whose state has no torrent fields' {
            { Invoke-Control (New-RomControlJob @{ kind = 'web'; step = 'downloading'; items = @() }) 'pause' } | Should -Not -Throw
            Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
        }
    }

    Context 'remove' {
        BeforeEach {
            $script:Staged = Join-Path $script:Save 'Game Name'
            New-Item -ItemType Directory -Path $script:Staged | Out-Null
            [System.IO.File]::WriteAllBytes((Join-Path $script:Staged 'part.bin'), [byte[]](1))
            [System.IO.File]::WriteAllBytes((Join-Path $script:Save 'another-job.bin'), [byte[]](1))
            $script:Work = Join-Path $script:Root 'rom/.dl-rom-torrent'
        }

        It 'removes the torrent it added with its files, and its working folder, but not the shared save path' {
            $job = New-RomControlJob (& $script:OwnedState)
            $work = Join-Path $script:Work $job.id
            New-Item -ItemType Directory -Path $work | Out-Null
            Invoke-Control $job 'remove'
            $change = @(Get-DlFakeQBittorrentChange -Handler $script:Http)
            $change.Count | Should -Be 1
            $change[0] | Should -BeLike "delete *hashes=$('a' * 40)*"
            $change[0] | Should -BeLike 'delete *deleteFiles=true*'
            Test-Path $work | Should -BeFalse
            Test-Path $script:Save | Should -BeTrue
            Test-Path (Join-Path $script:Save 'another-job.bin') | Should -BeTrue
        }

        It 'never removes a torrent the user already had, but still deletes the working folder' {
            $job = New-RomControlJob (& $script:OwnedState $false)
            $work = Join-Path $script:Work $job.id
            New-Item -ItemType Directory -Path $work | Out-Null
            Invoke-Control $job 'remove'
            Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
            Test-Path $work | Should -BeFalse
            Test-Path $script:Staged | Should -BeTrue
        }

        It 'deletes the leftover content of an owned torrent whose entry is gone' {
            Add-DlFakeQBittorrent -Handler ($script:Http = Use-DlFakeHttp)
            $state = & $script:OwnedState
            $state.contentPath = $script:Staged
            Invoke-Control (New-RomControlJob $state) 'remove'
            Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
            Test-Path $script:Staged | Should -BeFalse
            Test-Path (Join-Path $script:Save 'another-job.bin') | Should -BeTrue
        }

        It 'never deletes a content path that is not strictly inside the save path' -TestCases @(
            @{ Where = 'the save path itself' }
            @{ Where = 'a sibling folder' }
        ) {
            Add-DlFakeQBittorrent -Handler ($script:Http = Use-DlFakeHttp)
            $sibling = Join-Path $script:Root 'rom/precious'
            New-Item -ItemType Directory -Path $sibling | Out-Null
            [System.IO.File]::WriteAllBytes((Join-Path $sibling 'keep.bin'), [byte[]](1))
            $state = & $script:OwnedState
            $state.contentPath = if ($Where -eq 'the save path itself') { $script:Save } else { $sibling }
            Invoke-Control (New-RomControlJob $state) 'remove'
            Test-Path (Join-Path $script:Save 'another-job.bin') | Should -BeTrue
            Test-Path (Join-Path $sibling 'keep.bin') | Should -BeTrue
        }

        It 'works for a web job: only the working folder goes' {
            $job = New-RomControlJob @{ kind = 'web'; step = 'downloading'; items = @() }
            $work = Join-Path $script:Work $job.id
            New-Item -ItemType Directory -Path $work | Out-Null
            Invoke-Control $job 'remove'
            Test-Path $work | Should -BeFalse
            Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
        }
    }
}

Describe 'Invoke-DlRomControl for a PS5 job' {
    BeforeAll {
        Register-DlPs5ToolsStub
        function script:Set-Console {
            param([object[]]$Torrent = @(@{ hashString = 'abc' }))
            $script:Http.AddRoute('"method":"torrent-get"', (New-DlFakeResponse -Json @{ result = 'success'; arguments = @{ torrents = $Torrent } }))
            $script:Http.AddRoute('.', (New-DlFakeResponse -Json @{ result = 'success'; arguments = @{} }))
        }
        function script:Get-Sent { $script:Http.GetRequests() | ForEach-Object { $_.Body | ConvertFrom-Json } | Where-Object { $_.method -ne 'session-get' } }
    }
    AfterAll { Unregister-DlPs5ToolsStub }
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Set-DlModuleVariable -Name TRANSMISSION_SESSION_IDS -Value @{}
        Set-DlModuleVariable -Name PS5_LAST_ADDRESS -Value ''
        $script:Http = Use-DlFakeHttp
        Mock -ModuleName DlScripts Import-DlPs5Tools { }
        Mock -ModuleName DlScripts Get-PS5Config { @{ Hosts = @('console') } }
        $script:Ps5State = @{ kind = 'ps5'; ps5Hash = 'abc'; step = 'downloading'; items = @() }
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'refuses while the job is <Step>' -TestCases @(@{ Step = 'installing' }, @{ Step = 'filing' }, @{ Step = 'cleaning up' }) {
        Set-Console
        $script:Ps5State.step = $Step
        { Invoke-Control (New-RomControlJob $script:Ps5State) 'check' } | Should -Throw '*being installed, filed or added to Steam*'
    }

    It 'refuses while the PS5 does not answer' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Fault))
        { Invoke-Control (New-RomControlJob $script:Ps5State) 'check' } | Should -Throw '*does not answer*'
    }

    It 'needs no console once the download is deleted' {
        $script:Ps5State.ps5Hash = ''
        { Invoke-Control (New-RomControlJob $script:Ps5State) 'check' } | Should -Not -Throw
        @($script:Http.GetRequests()).Count | Should -Be 0
    }

    It 'pause stops the torrent on the PS5 only' {
        Set-Console
        Invoke-Control (New-RomControlJob $script:Ps5State) 'pause'
        @(Get-Sent).method | Should -Be @('torrent-stop')
        @(Get-Sent)[0].arguments.ids | Should -Be 'abc'
        @($script:Http.GetRequests() | Where-Object { $_.Uri -notlike 'http://console:9091/*' }).Count | Should -Be 0
    }

    It 'remove removes the torrent when it is still there' {
        Set-Console
        Invoke-Control (New-RomControlJob $script:Ps5State) 'remove'
        @(Get-Sent).method | Should -Be @('torrent-get', 'torrent-remove')
        @($script:Http.GetRequests() | Where-Object { $_.Uri -notlike 'http://console:9091/*' }).Count | Should -Be 0
    }

    It 'remove leaves the console alone when the torrent is gone' {
        Set-Console -Torrent @()
        Invoke-Control (New-RomControlJob $script:Ps5State) 'remove'
        @(Get-Sent).method | Should -Be @('torrent-get')
    }
}
