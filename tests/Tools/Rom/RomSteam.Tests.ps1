# Tests for Tools/Rom/RomSteam.ps1 - the Game Mode gate and the deferred Steam sync queue.
# The property that matters is that the queue is never lost: it survives a refused drain, a failed sync and a
# second ROM landing in the same folder. Only a temp root is touched: the wrapper is a script in it that records
# its arguments, and Steam ROM Manager never runs.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest

    function New-RomDir {
        param([string]$Name)
        $dir = Join-Path (Join-Path $script:Root 'roms') $Name
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        return $dir
    }
    function Get-Queue { InModuleScope DlScripts { @(Get-RomQueueEntry) } }
    # The --rom-dir of every sync the fake srm-wrapper was asked for.
    function Get-Synced {
        if (Test-Path -LiteralPath $script:SrmLog) { @(Get-Content -LiteralPath $script:SrmLog) | ForEach-Object { ($_ -split '\|')[1] } }
    }
    # srm-wrapper and Steam ROM Manager are both files in the test root, never this PC's.
    function Set-SteamConfig {
        param([hashtable]$Rom = @{}, [int]$WrapperExit = 0)
        $wrapper = Join-Path $script:Root 'srm-wrapper.ps1'
        Set-Content -LiteralPath $wrapper -Value "Add-Content -LiteralPath '$($script:SrmLog)' -Value (`$args -join '|'); exit $WrapperExit"
        $srm = Join-Path $script:Root 'srm.exe'
        Set-Content -LiteralPath $srm -Value ''
        $values = @{ srmWrapperCmd = $wrapper; srmExe = $srm }
        foreach ($key in $Rom.Keys) { $values[$key] = $Rom[$key] }
        Set-DlTestConfig @{ rom = $values; destinations = @{ rom = (Join-Path $script:Root 'roms') } }
    }
    # Game Mode as SteamOS reports it: not Windows, and systemd says the gamescope session is active.
    function Enter-GameMode {
        Mock -ModuleName DlScripts Test-DlWindows { $false }
        function global:systemctl { 'active' }
    }
}

Describe 'The Game Mode gate' {

    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:SrmLog = Join-Path $script:Root 'srm.log'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Start-Process { throw 'no process may start' }
        Mock -ModuleName DlScripts Get-Process { } -ParameterFilter { $Name -eq 'steam' }
        Set-SteamConfig
    }
    AfterEach {
        Remove-Item -Path Function:\systemctl -ErrorAction SilentlyContinue
        Remove-DlTestRoot -Root $script:Root
    }

    It 'runs srm add itself when srm-wrapper fails' {
        Set-SteamConfig -WrapperExit 1
        Mock -ModuleName DlScripts Start-Process { [pscustomobject]@{ ExitCode = 0 } }
        InModuleScope DlScripts -Parameters @{ Dest = (New-RomDir 'ps2') } { param($Dest) Sync-RomToSteam -RomDest $Dest }
        Should -Invoke -ModuleName DlScripts Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -eq (Join-Path $script:Root 'srm.exe') -and $ArgumentList -eq 'add' }
    }

    It 'queues instead of running Steam ROM Manager in Game Mode' {
        Enter-GameMode
        $dest = New-RomDir 'ps2'
        InModuleScope DlScripts -Parameters @{ Dest = $dest; Base = $script:Root } { param($Dest, $Base) Sync-RomToSteam -RomDest $Dest -RomsBase $Base -InstalledCount 1 }
        Get-Synced | Should -BeNullOrEmpty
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
        Enter-GameMode
        Set-SteamConfig -Rom @{ srmDeferInGameMode = $false }
        $dest = New-RomDir 'ps2'
        InModuleScope DlScripts -Parameters @{ Dest = $dest; Base = $script:Root } { param($Dest, $Base) Sync-RomToSteam -RomDest $Dest -RomsBase $Base }
        Get-Synced | Should -Be $dest
        @(Get-Queue).Count | Should -Be 0
    }

    It 'syncs without queueing in Desktop Mode' {
        $dest = New-RomDir 'ps2'
        InModuleScope DlScripts -Parameters @{ Dest = $dest; Base = $script:Root } { param($Dest, $Base) Sync-RomToSteam -RomDest $Dest -RomsBase $Base -InstalledCount 1 }
        Get-Synced | Should -Be $dest
        @(Get-Queue).Count | Should -Be 0
    }
}

Describe 'Invoke-RomSteamDrain' {

    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:SrmLog = Join-Path $script:Root 'srm.log'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Start-Process { throw 'no process may start' }
        Mock -ModuleName DlScripts Get-Process { } -ParameterFilter { $Name -eq 'steam' }
        Set-SteamConfig
        InModuleScope DlScripts { Get-RomRoot } | Should -BeLike "$($script:Root)*"
    }
    AfterEach {
        Remove-Item -Path Function:\systemctl -ErrorAction SilentlyContinue
        Remove-DlTestRoot -Root $script:Root
    }

    It 'syncs each entry and clears it' {
        $a = New-RomDir 'ps2'
        $b = New-RomDir 'psp'
        InModuleScope DlScripts -Parameters @{ A = $a; B = $b } { param($A, $B) Add-RomQueueEntry -RomDest $A | Out-Null; Add-RomQueueEntry -RomDest $B | Out-Null }
        $outcome = InModuleScope DlScripts { Invoke-RomSteamDrain }
        $outcome.Drained | Should -Be 2
        @(Get-Queue).Count | Should -Be 0
        @(Get-Synced | Sort-Object) | Should -Be @($a, $b)
    }

    It 'keeps a failed entry, recording the attempt and the error' {
        Set-SteamConfig -WrapperExit 1
        Mock -ModuleName DlScripts Start-Process { throw 'simulated SRM failure' }
        InModuleScope DlScripts -Parameters @{ A = (New-RomDir 'ps2') } { param($A) Add-RomQueueEntry -RomDest $A | Out-Null }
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
        Get-Synced | Should -BeNullOrEmpty
    }

    It 'survives an unreadable queue file instead of blocking the queue' {
        InModuleScope DlScripts -Parameters @{ A = (New-RomDir 'ps2') } { param($A) Add-RomQueueEntry -RomDest $A | Out-Null; Set-Content -LiteralPath (Join-Path (Get-RomQueueDir) 'corrupt.json') -Value '{ not json' }
        (InModuleScope DlScripts { Invoke-RomSteamDrain }).Drained | Should -Be 1
    }

    It 'runs one full pass over the ROM root when nothing is queued' {
        $outcome = InModuleScope DlScripts { Invoke-RomSteamDrain }
        $outcome.Mode | Should -Be 'full'
        Get-Synced | Should -Be (Join-Path $script:Root 'roms')
    }

    It 'refuses to drain in Game Mode without losing the queue' {
        Enter-GameMode
        InModuleScope DlScripts -Parameters @{ A = (New-RomDir 'ps2') } { param($A) Add-RomQueueEntry -RomDest $A | Out-Null }
        $outcome = InModuleScope DlScripts { Invoke-RomSteamDrain }
        $outcome.Mode | Should -Be 'gamemode'
        $outcome.Drained | Should -Be 0
        @(Get-Queue).Count | Should -Be 1
        Get-Synced | Should -BeNullOrEmpty
    }

    It 'the steam-sync command reports a Game Mode refusal as failed and a drain as saved' {
        InModuleScope DlScripts -Parameters @{ A = (New-RomDir 'ps2') } { param($A) Add-RomQueueEntry -RomDest $A | Out-Null }
        Enter-GameMode
        (InModuleScope DlScripts { Invoke-DlSteamSync }).status | Should -Be 'failed'
        Mock -ModuleName DlScripts Test-DlWindows { $true }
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
