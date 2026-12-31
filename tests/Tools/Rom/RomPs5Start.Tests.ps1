# Tests for Tools/Rom/RomPs5Start.ps1. The console (PS5Tools, Transmission) and the bot are mocked; the job store is real.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Start-It {
        InModuleScope DlScripts {
            $request = [pscustomobject]@{ Query = 'game'; Region = ''; NoExtract = $false; NoSteam = $false; To = 'ps5'; Plan = [pscustomobject]@{ Folder = 'ps4'; Bot = 'bot' } }
            $result = [pscustomobject]@{ Title = 'Game [FPKG]'; SizeText = '1 GB'; DownloadCmd = '/download1' }
            $option = [pscustomobject]@{ Raw = $result }
            & (Get-RomSource -Name ps5).Start $option $request @{ Peer = 1; Family = 'f' }
        }
    }
    function script:New-Torrent {
        param([string]$File = 'My Game/game.pkg')
        [pscustomobject]@{ name = @($File -split '/')[0]; sizeWhenDone = [long]100; files = @([pscustomobject]@{ name = $File; length = [long]100 }) }
    }
}

AfterAll { Remove-Variable Ps5Calls, Ps5Torrent -Scope Global -ErrorAction SilentlyContinue }

Describe 'Start-RomPs5Job' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        $global:Ps5Calls = New-Object System.Collections.ArrayList
        $global:Ps5Torrent = New-Torrent
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'data') -Force | Out-Null
        $torrentFile = Join-Path $script:Root 'data/x.torrent'
        Set-Content -LiteralPath $torrentFile -Value 'd4:infoe'
        Mock -ModuleName DlScripts Write-DlLog { }
        Mock -ModuleName DlScripts Import-DlPs5Tools { }
        Mock -ModuleName DlScripts Get-DlPs5Address { 'console' }
        Mock -ModuleName DlScripts Get-RomTorrentFile { @{ Path = (Join-Path $env:DL_DATA_HOME 'x.torrent') } }
        Mock -ModuleName DlScripts Add-TransmissionTorrent { [void]$global:Ps5Calls.Add('add'); @{ Hash = 'abc'; Name = 'My Game'; AlreadyPresent = $false } }
        Mock -ModuleName DlScripts Get-TransmissionTorrent { [void]$global:Ps5Calls.Add('get'); $global:Ps5Torrent }
        Mock -ModuleName DlScripts Get-TransmissionFreeSpace { [void]$global:Ps5Calls.Add('space'); [long]1GB }
        Mock -ModuleName DlScripts Rename-TransmissionPath { [void]$global:Ps5Calls.Add("rename $Path"); $global:Ps5Torrent = New-Torrent 'My_Game/game.pkg' }
        Mock -ModuleName DlScripts Start-TransmissionTorrent { [void]$global:Ps5Calls.Add('start') }
        Mock -ModuleName DlScripts Remove-TransmissionTorrent { [void]$global:Ps5Calls.Add('remove') }
        Mock -ModuleName DlScripts Start-DlJob { [void]$global:Ps5Calls.Add('worker') }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'adds paused, checks, renames, plans again, then starts the torrent and the worker' {
        $job = Start-It
        $global:Ps5Calls | Should -Be @('add', 'get', 'space', 'rename My Game', 'get', 'start', 'worker')
        $job.destination | Should -Be 'PS5 home screen'
        $job.state.kind | Should -Be 'ps5'
        $job.state.ps5Hash | Should -Be 'abc'
        $job.state.torrentName | Should -Be 'My_Game'
        $job.state.command | Should -Be '/download1'
        $job.state.items[0].source | Should -Be 'My_Game/game.pkg'
        $job.state.verified | Should -BeFalse
        $job.state.ContainsKey('hash') | Should -BeFalse
    }

    It 'fails clearly, before asking the bot, when the PS5 does not answer' {
        Mock -ModuleName DlScripts Get-DlPs5Address { $null }
        { Start-It } | Should -Throw '*The PS5 does not answer*'
        Should -Invoke -ModuleName DlScripts Get-RomTorrentFile -Times 0 -Exactly
    }

    It 'leaves a download the PS5 already had alone' {
        Mock -ModuleName DlScripts Add-TransmissionTorrent { @{ Hash = 'abc'; Name = 'My Game'; AlreadyPresent = $true } }
        { Start-It } | Should -Throw '*already has this download (My Game)*'
        Should -Invoke -ModuleName DlScripts Remove-TransmissionTorrent -Times 0 -Exactly
    }

    It 'takes the torrent off again when <Name>' -TestCases @(
        @{ Name = 'the release is refused'; File = 'G/game.7z'; Says = '*cannot unpack*' }
        @{ Name = 'there is no room'; File = 'My Game/game.pkg'; Says = '*needs 200 B and 10 B is free*' }
        @{ Name = 'a rename fails'; File = 'My Game/game.pkg'; Says = '*rename refused*' }
    ) {
        $global:Ps5Torrent = New-Torrent $File
        if ($Name -eq 'there is no room') { Mock -ModuleName DlScripts Get-TransmissionFreeSpace { [long]10 } }
        if ($Name -eq 'a rename fails') { Mock -ModuleName DlScripts Rename-TransmissionPath { throw 'rename refused' } }
        { Start-It } | Should -Throw $Says
        Should -Invoke -ModuleName DlScripts Remove-TransmissionTorrent -Times 1 -Exactly -ParameterFilter { $Hash -eq 'abc' }
        Should -Invoke -ModuleName DlScripts Start-TransmissionTorrent -Times 0 -Exactly
        (InModuleScope DlScripts { @(Get-DlJobList).Count }) | Should -Be 0
    }

    It 'marks the job failed and takes the torrent off when the worker cannot start' {
        Mock -ModuleName DlScripts Start-DlJob { throw 'no process' }
        { Start-It } | Should -Throw 'no process'
        Should -Invoke -ModuleName DlScripts Remove-TransmissionTorrent -Times 1 -Exactly
        (InModuleScope DlScripts { @(Get-DlJobList)[0].status }) | Should -Be 'failed'
    }
}
