# Tests for Tools/Rom/RomPs5Plan.ps1: the pure rules of dl rom --to ps5.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Get-RomPs5Plan', 'Get-RomPs5Rename', 'Get-RomPs5Destination'
    function script:New-Files {
        param([hashtable]$Map)
        @($Map.GetEnumerator() | ForEach-Object { [pscustomobject]@{ name = $_.Key; length = [long]$_.Value } })
    }
}

Describe 'Get-RomPs5Plan' {
    It 'takes <File> on <Platform> to <Action> <Target>' -TestCases @(
        @{ Platform = 'ps4'; File = 'G/game.pkg'; Action = 'install'; Target = '' }
        @{ Platform = 'ps5'; File = 'G/game.ffpkg'; Action = 'move'; Target = '/data/homebrew/game.ffpkg' }
        @{ Platform = 'ps4'; File = 'G/game.exfat'; Action = 'move'; Target = '/data/homebrew/game.exfat' }
        @{ Platform = 'ps3'; File = 'G/game.iso'; Action = 'move'; Target = '/data/homebrew/PPSA99303/rpcs3/games/game.iso' }
        @{ Platform = 'switch'; File = 'G/game.xci'; Action = 'move'; Target = '/data/prosperoeden/roms/game.xci' }
        @{ Platform = 'switch'; File = 'G/game.nsz'; Action = 'unpack'; Target = '/data/prosperoeden/roms/game.nsp' }
        @{ Platform = 'ps2'; File = 'game.chd'; Action = 'move'; Target = '/data/PCSX2/games/game.chd' }
        @{ Platform = 'psp'; File = 'G/game.cso'; Action = 'move'; Target = '/data/homebrew/PPSA99131/memstick/PSP/GAME/game.cso' }
        @{ Platform = 'gc'; File = 'G/game.rvz'; Action = 'move'; Target = '/data/porpoise/games/game.rvz' }
        @{ Platform = 'wii'; File = 'G/game.wbfs'; Action = 'move'; Target = '/data/porpoise/games/game.wbfs' }
    ) {
        $plan = Get-RomPs5Plan -Platform $Platform -Title 'Game' -Files (New-Files @{ $File = 100; 'G/readme.txt' = 1 })
        $plan.Reason | Should -Be ''
        @($plan.Items).Count | Should -Be 1
        $plan.Items[0].action | Should -Be $Action
        $plan.Items[0].source | Should -Be $File
        $plan.Items[0].target | Should -Be $Target
        $plan.Items[0].status | Should -Be 'pending'
    }

    It 'adds the room an install and an unpack need' {
        (Get-RomPs5Plan -Platform ps4 -Title 'G' -Files (New-Files @{ 'a.pkg' = 100; 'b.txt' = 10 })).NeedBytes | Should -Be 210
        (Get-RomPs5Plan -Platform switch -Title 'G' -Files (New-Files @{ 'a.nsz' = 100 })).NeedBytes | Should -Be 260
        (Get-RomPs5Plan -Platform ps2 -Title 'G' -Files (New-Files @{ 'a.iso' = 100 })).NeedBytes | Should -Be 100
    }

    It 'refuses a release whose largest file it cannot use: <Name>' -TestCases @(
        @{ Name = 'an archive'; Platform = 'ps4'; Map = @{ 'G/game.7z' = 100; 'G/small.pkg' = 1 }; Says = '*a .7z file*cannot unpack*FPKG*' }
        @{ Name = 'a game folder'; Platform = 'ps5'; Map = @{ 'G/eboot.bin' = 100; 'G/sce_sys/param.json' = 1 }; Says = '*game folder*' }
        @{ Name = 'a wrong format'; Platform = 'ps2'; Map = @{ 'G/game.bin' = 100 }; Says = '*a .bin file*cannot use*' }
        @{ Name = 'a PS3 folder beside a bigger file'; Platform = 'ps3'; Map = @{ 'G/big.rar' = 100; 'G/x/PS3_GAME/a' = 1 }; Says = '*.rar*' }
    ) {
        $plan = Get-RomPs5Plan -Platform $Platform -Title 'G' -Files (New-Files $Map)
        @($plan.Items).Count | Should -Be 0
        $plan.Reason | Should -BeLike $Says
    }

    It 'takes only images or only packages from a mixed release, as the largest file says' {
        $images = Get-RomPs5Plan -Platform ps5 -Title 'G' -Files (New-Files @{ 'G/a.ffpkg' = 100; 'G/b.pkg' = 5 })
        @($images.Items | ForEach-Object { $_.source }) | Should -Be @('G/a.ffpkg')
        $packages = Get-RomPs5Plan -Platform ps5 -Title 'G' -Files (New-Files @{ 'G/a.pkg' = 100; 'G/update.pkg' = 50; 'G/b.ffpkg' = 5 })
        @($packages.Items).Count | Should -Be 2
        @($packages.Items | Where-Object { $_.action -ne 'install' }).Count | Should -Be 0
    }

    It 'gives several Switch files a folder named after the title' {
        $plan = Get-RomPs5Plan -Platform switch -Title "Luigi's Game" -Files (New-Files @{ 'G/base.nsp' = 100; 'G/u/update.nsz' = 10 })
        @($plan.Items | ForEach-Object { $_.target } | Sort-Object) | Should -Be @('/data/prosperoeden/roms/Luigis Game/base.nsp', '/data/prosperoeden/roms/Luigis Game/update.nsp')
    }

    It 'moves the PS3 game folder <Folder>' -TestCases @(
        @{ Folder = 'Game'; Path = 'Game/PS3_GAME/USRDIR/a.bin' }
        @{ Folder = 'Release/BLES00001'; Path = 'Release/BLES00001/PS3_GAME/USRDIR/a.bin' }
    ) {
        $plan = Get-RomPs5Plan -Platform ps3 -Title 'G' -Files (New-Files @{ $Path = 100; 'Release/x.txt' = 1 })
        $plan.Items[0].source | Should -Be $Folder
        $plan.Items[0].target | Should -Be "/data/homebrew/PPSA99303/rpcs3/games/$(@($Folder -split '/')[-1])"
    }

    It 'names the destination of a job without a drive-like colon' {
        Get-RomPs5Destination -Platform ps4 | Should -Be 'PS5 home screen'
        Get-RomPs5Destination -Platform switch | Should -Be 'PS5 switch'
    }
}

Describe 'Get-RomPs5Rename' {
    It 'renames parents before children, each folder once' {
        $steps = @(Get-RomPs5Rename -Path 'My Game [FPKG]/a file.pkg', 'My Game [FPKG]/b (v2).pkg', 'My Game [FPKG]/read me.txt')
        @($steps | ForEach-Object { "$($_.Path)>$($_.Name)" }) | Should -Be @(
            'My Game [FPKG]>My_Game_FPKG_', 'My_Game_FPKG_/a file.pkg>a_file.pkg', 'My_Game_FPKG_/b (v2).pkg>b_v2_.pkg')
    }

    It 'does not take a name that is already there' {
        $steps = @(Get-RomPs5Rename -Path 'G/a b.pkg', 'G/a_b.pkg', 'G/a(b.pkg')
        @($steps | ForEach-Object { $_.Name }) | Should -Be @('_a_b.pkg', '__a_b.pkg')
    }

    It 'has nothing to do for safe paths or files that are not packages' {
        @(Get-RomPs5Rename -Path 'G/a.pkg', 'G/x y.iso').Count | Should -Be 0
    }
}
