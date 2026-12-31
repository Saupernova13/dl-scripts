# Tests for Tools/Rom/RomPs5Worker.ps1. The console is a fake Transmission server with a scripted list of torrent states
# and stubbed PS5Tools commands; the clock only moves when the worker waits; the job store is real.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Register-DlPs5ToolsStub

    function script:New-Ps5Job {
        param([object[]]$Items = @(@{ action = 'install'; source = 'G/game.pkg'; target = ''; status = 'pending' }), [bool]$Verified = $false)
        InModuleScope DlScripts -Parameters @{ Items = $Items; Verified = $Verified } {
            param($Items, $Verified)
            $state = @{ kind = 'ps5'; platform = 'ps4'; ps5Hash = 'abc'; torrentName = 'G'; items = @($Items); verified = $Verified; installed = @(); manualNote = ''; step = 'downloading' }
            $job = New-DlJob -Tool 'rom' -Title 'Game' -Destination 'PS5 home screen' -Unit bytes -State $state
            Get-DlJobRecord -Id $job.id
        }
    }
    function script:Invoke-Worker {
        param($Job)
        InModuleScope DlScripts -Parameters @{ Job = $Job } { Invoke-DlRomJob -Job $Job }
    }
    # status: 0 stopped, 2 verifying, 4 downloading.
    function script:Get-State {
        param([int]$Status, [int]$Left)
        @{ torrents = @(@{ name = 'G'; status = $Status; error = 0; errorString = ''; leftUntilDone = $Left; sizeWhenDone = 100; haveValid = 100 - $Left; haveUnchecked = 0 }) }
    }
    # What each look at the torrent answers, in order; the last one repeats. 'down' is a console that does not answer.
    function script:Set-Console {
        param([object[]]$Look)
        foreach ($state in $Look) {
            $response = if ($state -is [string]) { New-DlFakeResponse -Fault } else { New-DlFakeResponse -Json @{ result = 'success'; arguments = $state } }
            $script:Http.AddRoute('"method":"torrent-get"', $response)
        }
        $script:Http.AddRoute('.', (New-DlFakeResponse -Json @{ result = 'success'; arguments = @{} }))
    }
    # What was done to the torrent, in order.
    function global:Get-Ps5Call {
        @($global:Http.GetRequests() | ForEach-Object { ($_.Body | ConvertFrom-Json).method } | Where-Object { $_ -notin 'session-get', 'torrent-get' })
    }

    $script:Gone = @{ torrents = @() }
    # Stopped, downloaded, stopped for the verify, verifying, verified.
    $script:Full = @((Get-State 0 100), (Get-State 4 0), (Get-State 0 0), (Get-State 2 0), (Get-State 0 0))
}

AfterAll {
    Unregister-DlPs5ToolsStub
    Remove-Item -Path function:Get-Ps5Call -ErrorAction SilentlyContinue
    Remove-Variable Ps5, Http -Scope Global -ErrorAction SilentlyContinue
}

Describe 'The PS5 job' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Set-DlModuleVariable -Name TRANSMISSION_SESSION_IDS -Value @{}
        Set-DlModuleVariable -Name PS5_LAST_ADDRESS -Value ''
        $script:Http = Use-DlFakeHttp
        $global:Http = $script:Http
        $global:Ps5 = @{ Now = [datetime]'2026-01-01'; Done = New-Object System.Collections.ArrayList; AtInstall = $null; Types = @{} }
        Mock -ModuleName DlScripts Get-DlUtcNow { $global:Ps5.Now }
        Mock -ModuleName DlScripts Wait-DlDelay { $global:Ps5.Now = $global:Ps5.Now.AddSeconds($Seconds) }
        Mock -ModuleName DlScripts Import-DlPs5Tools { }
        Mock -ModuleName DlScripts Get-PS5Config { @{ Hosts = @('console') } }
        Mock -ModuleName DlScripts Install-PS5Pkg {
            $global:Ps5.AtInstall = Get-Ps5Call
            [void]$global:Ps5.Done.Add("install $($Remote -join ',')")
            [pscustomobject]@{ Kind = 'Game'; TitleId = 'CUSA1'; InstalledPath = '/x'; AlreadyInstalled = $false }
        }
        Mock -ModuleName DlScripts Get-PS5Item {
            [pscustomobject]@{ Type = $(if ($global:Ps5.Types.ContainsKey($Remote)) { $global:Ps5.Types[$Remote] } else { 'Missing' }) }
        }
        Mock -ModuleName DlScripts New-PS5Directory { }
        Mock -ModuleName DlScripts Move-PS5Item { [void]$global:Ps5.Done.Add("move $Remote>$To") }
        Mock -ModuleName DlScripts Expand-PS5Nsz { [void]$global:Ps5.Done.Add("unpack $Remote>$To") }
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'downloads, stops, verifies, installs and then deletes the download' {
        Set-Console ($script:Full + $script:Gone)
        $job = New-Ps5Job
        $outcome = Invoke-Worker $job
        $outcome.Status | Should -Be 'completed'
        $outcome.Message | Should -Be 'On the PS5: CUSA1. The download was deleted from the console.'
        $global:Ps5.AtInstall | Should -Be @('torrent-start-now', 'torrent-stop', 'torrent-verify')
        $global:Ps5.Done | Should -Be @('install /data/torrents/G/game.pkg')
        Get-Ps5Call | Should -Be @('torrent-start-now', 'torrent-stop', 'torrent-verify', 'torrent-stop', 'torrent-remove')
        $job.state.verified | Should -BeTrue
        $job.state.ps5Hash | Should -Be ''
    }

    It 'moves and unpacks files where the plan says' {
        Set-Console ($script:Full + $script:Gone)
        $job = New-Ps5Job -Items @(
            @{ action = 'move'; source = 'G/a.nsp'; target = '/data/roms/G/a.nsp'; status = 'pending' }
            @{ action = 'unpack'; source = 'G/b.nsz'; target = '/data/roms/G/b.nsp'; status = 'pending' })
        (Invoke-Worker $job).Message | Should -BeLike 'On the PS5: /data/roms/G/a.nsp, /data/roms/G/b.nsp.*'
        $global:Ps5.Done | Should -Be @('move /data/torrents/G/a.nsp>/data/roms/G/a.nsp', 'unpack /data/torrents/G/b.nsz>/data/roms/G/b.nsp')
        Should -Invoke -ModuleName DlScripts New-PS5Directory -ParameterFilter { $Remote -eq '/data/roms/G' }
    }

    It 'downloads again after a bad verify' {
        Set-Console (@((Get-State 0 100), (Get-State 4 0), (Get-State 0 0), (Get-State 2 0), (Get-State 0 50)) + $script:Full[1..4] + $script:Gone)
        (Invoke-Worker (New-Ps5Job)).Status | Should -Be 'completed'
        @(Get-Ps5Call | Where-Object { $_ -eq 'torrent-verify' }).Count | Should -Be 2
        $global:Ps5.Done.Count | Should -Be 1
    }

    It 'gives up after five bad verifies and keeps the torrent' {
        $round = @((Get-State 4 0), (Get-State 0 0), (Get-State 2 0), (Get-State 0 50))
        Set-Console (@(Get-State 0 100) + $round + $round + $round + $round + $round)
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike '*failed verification 5 times*'
        Get-Ps5Call | Should -Not -Contain 'torrent-remove'
    }

    It 'does not count a console that is away as a stall' {
        # Two hours of looks, past the one hour stall limit.
        Mock -ModuleName DlScripts Wait-DlDelay { $global:Ps5.Now = $global:Ps5.Now.AddSeconds(600) }
        Set-Console (@(Get-State 4 100) + @('down') * 12 + @(Get-State 4 100) + $script:Full[1..4] + $script:Gone)
        (Invoke-Worker (New-Ps5Job)).Status | Should -Be 'completed'
    }

    It 'gives up when the console never answers' {
        Mock -ModuleName DlScripts Wait-DlDelay { $global:Ps5.Now = $global:Ps5.Now.AddHours(6) }
        Set-Console @('down')
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike 'The PS5 has not answered*'
    }

    It 'fails a stalled download after shaking it, and keeps the torrent' {
        Mock -ModuleName DlScripts Wait-DlDelay { $global:Ps5.Now = $global:Ps5.Now.AddSeconds(300) }
        Set-Console @(Get-State 4 100)
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike 'stalled: no progress*'
        @(Get-Ps5Call | Where-Object { $_ -eq 'torrent-stop' }).Count | Should -BeGreaterThan 1
        Get-Ps5Call | Should -Not -Contain 'torrent-remove'
    }

    It 'says so when the download was removed on the console' {
        Set-Console @($script:Gone)
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike '*no longer on the PS5*'
    }

    It 'keeps the torrent when the install fails' {
        Set-Console $script:Full
        Mock -ModuleName DlScripts Install-PS5Pkg { throw 'the console rejected it' }
        (Invoke-Worker (New-Ps5Job)).Status | Should -Be 'failed'
        Get-Ps5Call | Should -Not -Contain 'torrent-remove'
    }

    It 'only cleans up when every item is done' {
        Set-Console @($script:Gone)
        $job = New-Ps5Job -Verified $true -Items @(@{ action = 'install'; source = 'G/game.pkg'; target = ''; status = 'done' })
        (Invoke-Worker $job).Status | Should -Be 'completed'
        Get-Ps5Call | Should -Be @('torrent-stop', 'torrent-remove')
    }

    It 'takes a moved file whose source is gone as done' {
        Set-Console @($script:Gone)
        $global:Ps5.Types['/data/roms/a.nsp'] = 'File'
        $job = New-Ps5Job -Verified $true -Items @(@{ action = 'move'; source = 'G/a.nsp'; target = '/data/roms/a.nsp'; status = 'pending' })
        (Invoke-Worker $job).Status | Should -Be 'completed'
        $global:Ps5.Done.Count | Should -Be 0
    }

    It 'never overwrites what is already on the console' {
        Set-Console @($script:Gone)
        $global:Ps5.Types['/data/roms/a.nsp'] = 'File'
        $global:Ps5.Types['/data/torrents/G/a.nsp'] = 'File'
        $job = New-Ps5Job -Verified $true -Items @(@{ action = 'move'; source = 'G/a.nsp'; target = '/data/roms/a.nsp'; status = 'pending' })
        (Invoke-Worker $job).Message | Should -Be 'Already on the PS5: /data/roms/a.nsp'
        $global:Ps5.Done.Count | Should -Be 0
        @(Get-Ps5Call).Count | Should -Be 0
    }

    It 'accepts an unpack the console finished after the job was stopped' {
        Set-Console @($script:Gone)
        $global:Ps5.Types['/data/torrents/G/b.nsz'] = 'File'
        $global:Ps5.Types['/data/roms/b.nsp'] = 'File'
        $job = New-Ps5Job -Verified $true -Items @(@{ action = 'unpack'; source = 'G/b.nsz'; target = '/data/roms/b.nsp'; status = 'started' })
        (Invoke-Worker $job).Message | Should -BeLike 'On the PS5: /data/roms/b.nsp.*'
        $global:Ps5.Done.Count | Should -Be 0
    }

    It 'names a folder the removal left behind' {
        Set-Console ($script:Full + $script:Gone)
        $global:Ps5.Types['/data/torrents/G'] = 'Directory'
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike '*delete it by hand: /data/torrents/G'
    }

    It 'fails a cleanup it cannot do and keeps the hash for the next try' {
        # The torrent stays listed after the removal.
        Set-Console $script:Full
        $job = New-Ps5Job
        $outcome = Invoke-Worker $job
        $outcome.Message | Should -BeLike 'Installed, but the download could not be deleted from the PS5: *dl resume * tries again.'
        $job.state.ps5Hash | Should -Be 'abc'
    }
}
