# Tests for Tools/Rom/RomPs5Worker.ps1. The console is a small fake behind mocks and the clock only moves when the
# worker waits; the job store is real.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest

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
}

AfterAll { Remove-Variable Ps5 -Scope Global -ErrorAction SilentlyContinue }

Describe 'The PS5 job' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        # status: 0 stopped, 2 verifying, 4 downloading. Verify results are taken from BadVerifies.
        $global:Ps5 = @{ Now = [datetime]'2026-01-01'; Calls = New-Object System.Collections.ArrayList; Status = 0; Left = 100; Have = 0; Grows = $true
            Verifying = $false; BadVerifies = 0; Gone = $false; Down = 0; Types = @{} }
        Mock -ModuleName DlScripts Write-DlLog { }
        Mock -ModuleName DlScripts Get-DlUtcNow { $global:Ps5.Now }
        Mock -ModuleName DlScripts Wait-DlDelay { $global:Ps5.Now = $global:Ps5.Now.AddSeconds($Seconds) }
        Mock -ModuleName DlScripts Import-DlPs5Tools { }
        Mock -ModuleName DlScripts Get-DlPs5Address { 'console' }
        Mock -ModuleName DlScripts Get-TransmissionTorrent {
            $ps5 = $global:Ps5
            if ($ps5.Down -gt 0) { $ps5.Down--; throw 'no route' }
            if ($ps5.Gone) { return $null }
            if ($ps5.Verifying) { $ps5.Verifying = $false; $status = 2 } else { $status = $ps5.Status }
            $torrent = [pscustomobject]@{ name = 'G'; status = $status; error = 0; errorString = ''; leftUntilDone = $ps5.Left; sizeWhenDone = 100; haveValid = $ps5.Have; haveUnchecked = 0 }
            # A running download finishes on the look after the first.
            if ($ps5.Status -eq 4 -and $ps5.Grows) { $ps5.Have = 100; $ps5.Left = 0 }
            return $torrent
        }
        Mock -ModuleName DlScripts Stop-TransmissionTorrent { [void]$global:Ps5.Calls.Add('stop'); $global:Ps5.Status = 0 }
        Mock -ModuleName DlScripts Start-TransmissionTorrent { [void]$global:Ps5.Calls.Add('start'); $global:Ps5.Status = 4 }
        Mock -ModuleName DlScripts Test-TransmissionTorrent {
            [void]$global:Ps5.Calls.Add('verify')
            $global:Ps5.Verifying = $true
            if ($global:Ps5.BadVerifies -gt 0) { $global:Ps5.BadVerifies--; $global:Ps5.Left = 50; $global:Ps5.Have = 50 }
        }
        Mock -ModuleName DlScripts Remove-TransmissionTorrent { [void]$global:Ps5.Calls.Add('remove'); $global:Ps5.Gone = $true }
        Mock -ModuleName DlScripts Install-DlPs5Pkg {
            [void]$global:Ps5.Calls.Add("install $($Path -join ',')")
            [pscustomobject]@{ Kind = 'Game'; TitleId = 'CUSA1'; InstalledPath = '/x'; AlreadyInstalled = $false }
        }
        Mock -ModuleName DlScripts Get-DlPs5ItemType { if ($global:Ps5.Types.ContainsKey($Path)) { $global:Ps5.Types[$Path] } else { 'Missing' } }
        Mock -ModuleName DlScripts New-DlPs5Directory { }
        Mock -ModuleName DlScripts Move-DlPs5Item { [void]$global:Ps5.Calls.Add("move $Path>$Destination") }
        Mock -ModuleName DlScripts Expand-DlPs5Nsz { [void]$global:Ps5.Calls.Add("unpack $Path>$Destination") }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'downloads, stops, verifies, installs and then deletes the download' {
        $job = New-Ps5Job
        $outcome = Invoke-Worker $job
        $outcome.Status | Should -Be 'completed'
        $outcome.Message | Should -Be 'On the PS5: CUSA1. The download was deleted from the console.'
        $global:Ps5.Calls | Should -Be @('start', 'stop', 'verify', 'install /data/torrents/G/game.pkg', 'stop', 'remove')
        $job.state.verified | Should -BeTrue
        $job.state.ps5Hash | Should -Be ''
    }

    It 'moves and unpacks files where the plan says' {
        $job = New-Ps5Job -Items @(
            @{ action = 'move'; source = 'G/a.nsp'; target = '/data/roms/G/a.nsp'; status = 'pending' }
            @{ action = 'unpack'; source = 'G/b.nsz'; target = '/data/roms/G/b.nsp'; status = 'pending' })
        (Invoke-Worker $job).Message | Should -BeLike 'On the PS5: /data/roms/G/a.nsp, /data/roms/G/b.nsp.*'
        $global:Ps5.Calls | Should -Contain 'move /data/torrents/G/a.nsp>/data/roms/G/a.nsp'
        $global:Ps5.Calls | Should -Contain 'unpack /data/torrents/G/b.nsz>/data/roms/G/b.nsp'
        Should -Invoke -ModuleName DlScripts New-DlPs5Directory -ParameterFilter { $Path -eq '/data/roms/G' }
    }

    It 'downloads again after a bad verify' {
        $global:Ps5.BadVerifies = 1
        (Invoke-Worker (New-Ps5Job)).Status | Should -Be 'completed'
        @($global:Ps5.Calls | Where-Object { $_ -eq 'verify' }).Count | Should -Be 2
        @($global:Ps5.Calls | Where-Object { $_ -like 'install*' }).Count | Should -Be 1
    }

    It 'gives up after five bad verifies and keeps the torrent' {
        $global:Ps5.BadVerifies = 99
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike '*failed verification 5 times*'
        $global:Ps5.Calls | Should -Not -Contain 'remove'
    }

    It 'does not count a console that is away as a stall' {
        $global:Ps5.Status = 4
        # Two hours of looks, past the one hour stall limit.
        Mock -ModuleName DlScripts Wait-DlDelay { $global:Ps5.Now = $global:Ps5.Now.AddSeconds(600) }
        $global:Ps5.Down = 12
        (Invoke-Worker (New-Ps5Job)).Status | Should -Be 'completed'
    }

    It 'gives up when the console never answers' {
        Mock -ModuleName DlScripts Wait-DlDelay { $global:Ps5.Now = $global:Ps5.Now.AddHours(6) }
        $global:Ps5.Down = [int]::MaxValue
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike 'The PS5 has not answered*'
    }

    It 'fails a stalled download after shaking it, and keeps the torrent' {
        $global:Ps5.Grows = $false
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike 'stalled: no progress*'
        @($global:Ps5.Calls | Where-Object { $_ -eq 'stop' }).Count | Should -BeGreaterThan 1
        $global:Ps5.Calls | Should -Not -Contain 'remove'
    }

    It 'says so when the download was removed on the console' {
        $global:Ps5.Gone = $true
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike '*no longer on the PS5*'
    }

    It 'keeps the torrent when the install fails' {
        Mock -ModuleName DlScripts Install-DlPs5Pkg { throw 'the console rejected it' }
        $outcome = Invoke-Worker (New-Ps5Job)
        $outcome.Status | Should -Be 'failed'
        $global:Ps5.Calls | Should -Not -Contain 'remove'
    }

    It 'only cleans up when every item is done' {
        $job = New-Ps5Job -Verified $true -Items @(@{ action = 'install'; source = 'G/game.pkg'; target = ''; status = 'done' })
        (Invoke-Worker $job).Status | Should -Be 'completed'
        $global:Ps5.Calls | Should -Be @('stop', 'remove')
    }

    It 'takes a moved file whose source is gone as done' {
        $global:Ps5.Types['/data/roms/a.nsp'] = 'File'
        $job = New-Ps5Job -Verified $true -Items @(@{ action = 'move'; source = 'G/a.nsp'; target = '/data/roms/a.nsp'; status = 'pending' })
        (Invoke-Worker $job).Status | Should -Be 'completed'
        @($global:Ps5.Calls | Where-Object { $_ -like 'move*' }).Count | Should -Be 0
    }

    It 'never overwrites what is already on the console' {
        $global:Ps5.Types['/data/roms/a.nsp'] = 'File'
        $global:Ps5.Types['/data/torrents/G/a.nsp'] = 'File'
        $job = New-Ps5Job -Verified $true -Items @(@{ action = 'move'; source = 'G/a.nsp'; target = '/data/roms/a.nsp'; status = 'pending' })
        (Invoke-Worker $job).Message | Should -Be 'Already on the PS5: /data/roms/a.nsp'
        $global:Ps5.Calls.Count | Should -Be 0
    }

    It 'accepts an unpack the console finished after the job was stopped' {
        $global:Ps5.Types['/data/torrents/G/b.nsz'] = 'File'
        $global:Ps5.Types['/data/roms/b.nsp'] = 'File'
        $job = New-Ps5Job -Verified $true -Items @(@{ action = 'unpack'; source = 'G/b.nsz'; target = '/data/roms/b.nsp'; status = 'started' })
        (Invoke-Worker $job).Message | Should -BeLike 'On the PS5: /data/roms/b.nsp.*'
        $global:Ps5.Calls | Should -Not -Contain 'unpack /data/torrents/G/b.nsz>/data/roms/b.nsp'
    }

    It 'names a folder the removal left behind' {
        $global:Ps5.Types['/data/torrents/G'] = 'Directory'
        (Invoke-Worker (New-Ps5Job)).Message | Should -BeLike '*delete it by hand: /data/torrents/G'
    }

    It 'fails a cleanup it cannot do and keeps the hash for the next try' {
        Mock -ModuleName DlScripts Remove-TransmissionTorrent { }
        $job = New-Ps5Job
        $outcome = Invoke-Worker $job
        $outcome.Message | Should -BeLike 'Installed, but the download could not be deleted from the PS5: *dl resume * tries again.'
        $job.state.ps5Hash | Should -Be 'abc'
    }
}
