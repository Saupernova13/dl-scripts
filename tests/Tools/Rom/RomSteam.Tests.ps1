# Tests for Tools/Rom/RomSteam.ps1 - the Game Mode gate and the deferred Steam sync queue.
# The property that matters is that the queue is never lost: it survives a refused drain, a failed sync and a
# second ROM landing in the same folder. Only a temp data root is touched; Steam ROM Manager never runs.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Mock -ModuleName DlScripts Write-DlLog { }
    $script:Root = New-DlTestRoot

    function New-RomDir {
        param([string]$Name)
        $dir = Join-Path $script:Root $Name
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        return $dir
    }
    function Get-Queue { InModuleScope DlScripts { @(Get-RomQueueEntry) } }
}

AfterAll { Remove-DlTestRoot $script:Root }

Describe 'The Game Mode gate' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Get-ChildItem -LiteralPath (Get-RomQueueDir) -Filter '*.json' -ErrorAction SilentlyContinue | Remove-Item -Force }
        Mock -ModuleName DlScripts Invoke-RomSrmAdd { }
        Mock -ModuleName DlScripts Find-RomSrmWrapper { $null }
    }

    It 'queues instead of running Steam ROM Manager in Game Mode' {
        Mock -ModuleName DlScripts Test-RomGameMode { $true }
        $dest = New-RomDir 'ps2'
        InModuleScope DlScripts -Parameters @{ Dest = $dest; Base = $script:Root } { param($Dest, $Base) Sync-RomToSteam -RomDest $Dest -RomsBase $Base -InstalledCount 1 }
        Should -Invoke -ModuleName DlScripts Invoke-RomSrmAdd -Times 0
        @(Get-Queue).Count | Should -Be 1
    }

    It 'folds a second ROM for the same folder into one entry and keeps different folders apart' {
        $a = New-RomDir 'ps2'
        InModuleScope DlScripts -Parameters @{ A = $a; B = (New-RomDir 'psp') } {
            param($A, $B)
            Add-RomQueueEntry -RomDest $A -InstalledCount 1 -Title 'First' | Out-Null
            Add-RomQueueEntry -RomDest $A -InstalledCount 1 -Title 'Second' | Out-Null
            Add-RomQueueEntry -RomDest $B | Out-Null
        }
        $entries = @(Get-Queue)
        $entries.Count | Should -Be 2
        $ps2 = $entries | Where-Object { $_.romDest -eq $a }
        $ps2.installedCount | Should -Be 2
        $ps2.titles | Should -Contain 'Second'
    }

    It 'honours srmDeferInGameMode = false by syncing straight away' {
        Mock -ModuleName DlScripts Test-RomGameMode { $true }
        New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $env:DL_CONFIG_HOME 'config.json') -Value '{ "rom": { "srmDeferInGameMode": false } }'
        InModuleScope DlScripts -Parameters @{ Dest = (New-RomDir 'ps2'); Base = $script:Root } { param($Dest, $Base) Clear-DlConfigCache; Sync-RomToSteam -RomDest $Dest -RomsBase $Base }
        Remove-Item -LiteralPath (Join-Path $env:DL_CONFIG_HOME 'config.json') -Force
        Should -Invoke -ModuleName DlScripts Invoke-RomSrmAdd -Times 1
        @(Get-Queue).Count | Should -Be 0
    }

    It 'syncs without queueing in Desktop Mode' {
        Mock -ModuleName DlScripts Test-RomGameMode { $false }
        InModuleScope DlScripts -Parameters @{ Dest = (New-RomDir 'ps2'); Base = $script:Root } { param($Dest, $Base) Sync-RomToSteam -RomDest $Dest -RomsBase $Base -InstalledCount 1 }
        Should -Invoke -ModuleName DlScripts Invoke-RomSrmAdd -Times 1
        @(Get-Queue).Count | Should -Be 0
    }
}

Describe 'Invoke-RomSteamDrain' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Get-ChildItem -LiteralPath (Get-RomQueueDir) -Filter '*.json' -ErrorAction SilentlyContinue | Remove-Item -Force }
        Mock -ModuleName DlScripts Test-RomGameMode { $false }
        Mock -ModuleName DlScripts Complete-RomSyncSession { }
        Mock -ModuleName DlScripts Get-RomRoot { $script:Root }
        $global:RomSynced = @()
        $global:RomFlag = $null
        Mock -ModuleName DlScripts Sync-RomToSteam { $global:RomSynced += $RomDest; $global:RomFlag = [bool]$AlreadyDeferred }
    }
    AfterAll { Remove-Variable RomSynced, RomFlag -Scope Global -ErrorAction SilentlyContinue }

    It 'syncs each entry and clears it, passing -AlreadyDeferred so it cannot re-queue' {
        InModuleScope DlScripts -Parameters @{ A = (New-RomDir 'ps2'); B = (New-RomDir 'psp') } { param($A, $B) Add-RomQueueEntry -RomDest $A | Out-Null; Add-RomQueueEntry -RomDest $B | Out-Null }
        $outcome = InModuleScope DlScripts { Invoke-RomSteamDrain }
        $outcome.Drained | Should -Be 2
        @(Get-Queue).Count | Should -Be 0
        $global:RomSynced.Count | Should -Be 2
        $global:RomFlag | Should -BeTrue
    }

    It 'keeps a failed entry, recording the attempt and the error' {
        InModuleScope DlScripts -Parameters @{ A = (New-RomDir 'ps2') } { param($A) Add-RomQueueEntry -RomDest $A | Out-Null }
        Mock -ModuleName DlScripts Sync-RomToSteam { throw 'simulated SRM failure' }
        (InModuleScope DlScripts { Invoke-RomSteamDrain }).Drained | Should -Be 0
        $left = @(Get-Queue)
        $left.Count | Should -Be 1
        $left[0].attempts | Should -Be 1
        $left[0].lastError | Should -Match 'simulated SRM failure'
    }

    It 'drops an entry whose folder has since been deleted' {
        $dir = New-RomDir 'gone'
        InModuleScope DlScripts -Parameters @{ A = $dir } { param($A) Add-RomQueueEntry -RomDest $A | Out-Null }
        Remove-Item -LiteralPath $dir -Recurse -Force
        (InModuleScope DlScripts { Invoke-RomSteamDrain }).Drained | Should -Be 0
        @(Get-Queue).Count | Should -Be 0
        $global:RomSynced.Count | Should -Be 0
    }

    It 'survives an unreadable queue file instead of blocking the queue' {
        InModuleScope DlScripts -Parameters @{ A = (New-RomDir 'ps2') } { param($A) Add-RomQueueEntry -RomDest $A | Out-Null; Set-Content -LiteralPath (Join-Path (Get-RomQueueDir) 'corrupt.json') -Value '{ not json' }
        (InModuleScope DlScripts { Invoke-RomSteamDrain }).Drained | Should -Be 1
    }

    It 'runs one full pass when nothing is queued' {
        $outcome = InModuleScope DlScripts { Invoke-RomSteamDrain }
        $outcome.Mode | Should -Be 'full'
        $global:RomSynced.Count | Should -Be 1
    }

    It 'refuses to drain in Game Mode without losing the queue' {
        Mock -ModuleName DlScripts Test-RomGameMode { $true }
        InModuleScope DlScripts -Parameters @{ A = (New-RomDir 'ps2') } { param($A) Add-RomQueueEntry -RomDest $A | Out-Null }
        $outcome = InModuleScope DlScripts { Invoke-RomSteamDrain }
        $outcome.Mode | Should -Be 'gamemode'
        $outcome.Drained | Should -Be 0
        @(Get-Queue).Count | Should -Be 1
    }

    It 'the steam-sync command reports a Game Mode refusal as failed and a drain as saved' {
        Mock -ModuleName DlScripts Invoke-RomSteamDrain { @{ Drained = 0; Pending = 2; Mode = 'gamemode' } }
        (InModuleScope DlScripts { Invoke-DlSteamSync }).status | Should -Be 'failed'
        Mock -ModuleName DlScripts Invoke-RomSteamDrain { @{ Drained = 2; Pending = 0; Mode = 'queue' } }
        (InModuleScope DlScripts { Invoke-DlSteamSync }).status | Should -Be 'saved'
        (InModuleScope DlScripts { Get-DlCommand -Name 'steam-sync' }).Function | Should -Be 'Invoke-DlSteamSync'
    }
}

Describe 'Import-RomDesktopSessionEnv' {
    It 'needs no desktop session on Windows, so the built-in SRM run can go ahead' {
        Mock -ModuleName DlScripts Test-DlWindows { $true }
        InModuleScope DlScripts { Import-RomDesktopSessionEnv } | Should -BeTrue
    }
}
