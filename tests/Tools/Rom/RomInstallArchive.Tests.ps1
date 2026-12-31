# Tests for the archive side of Tools/Rom/RomInstall.ps1: every download that arrives packed, checked by exactly
# which files end up in the console folder. Real zips, and the real split-rar fixture (needs 7-Zip).

Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
Import-DlModuleForTest
# Decided at discovery: the rar tests are skipped on a machine without 7-Zip.
$have7z = & (Get-Module DlScripts) { try { [void](Find-DlNativeTool -Name '7z'); $true } catch { $false } }

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Invoke-RomInstall'
    InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
    $script:Scratch = New-DlTestRoot

    function New-TCase {
        $root = Join-Path $script:Scratch ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $c = @{ Root = $root; Src = (Join-Path $root 'src'); Roms = (Join-Path $root 'roms'); Work = (Join-Path $root 'work') }
        New-Item -ItemType Directory -Path $c.Src, $c.Roms -Force | Out-Null
        return $c
    }
    function Install-T {
        param($Case, [string]$Content, [string]$Folder, [string]$Mode = 'move', [switch]$NoExtract)
        return (Invoke-RomInstall -ContentPath $Content -RomDest (Join-Path $Case.Roms $Folder) -Title 'Game Title' `
                -Folder $Folder -Mode $Mode -WorkDir $Case.Work -NoExtract:$NoExtract)
    }
    function Get-TTree {
        param($Case, [string]$Folder)
        $dir = Join-Path $Case.Roms $Folder
        if (-not (Test-Path -LiteralPath $dir)) { return @() }
        return @(Get-ChildItem -LiteralPath $dir -Recurse -File | ForEach-Object { $_.FullName.Substring($dir.Length + 1).Replace('\', '/') } | Sort-Object)
    }
    $script:Cue = "FILE `"{0}`" BINARY`r`n  TRACK 01 MODE2/2352`r`n    INDEX 01 00:00:00`r`n"
}

AfterAll { Remove-DlTestRoot $script:Scratch }

Describe 'Disc images from a zip' {
    BeforeEach { $script:C = New-TCase }

    It 'files a multi-track cue with every track and leaves the junk' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'Game.cue' = ($script:Cue -f 'Game (Track 1).bin'); 'Game (Track 1).bin' = 'a'; 'Game (Track 2).bin' = 'b'; 'readme.txt' = 'x' }
        $r = Install-T $script:C $zip 'psx'
        Get-TTree $script:C 'psx' | Should -Be @('Game (Track 1).bin', 'Game (Track 2).bin', 'Game.cue')
        $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'psx') 'Game.cue'))
        $zip | Should -Not -Exist
        (Join-Path $script:C.Work 'extracted') | Should -Not -Exist
    }

    It 'gives a gdi with track01.bin names a folder of its own' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'disc.gdi' = "3`r`n1 0 4 2352 `"track01.bin`" 0`r`n"; 'track01.bin' = 'a'; 'track02.raw' = 'b'; 'track03.bin' = 'c' }
        $r = Install-T $script:C $zip 'dreamcast'
        Get-TTree $script:C 'dreamcast' | Should -Be @('Game Title/disc.gdi', 'Game Title/track01.bin', 'Game Title/track02.raw', 'Game Title/track03.bin')
        $r.Installed | Should -Be @((Join-Path (Join-Path (Join-Path $script:C.Roms 'dreamcast') 'Game Title') 'disc.gdi'))
    }

    It 'files a ccd with its img and sub' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'Game.ccd' = 'c'; 'Game.img' = 'i'; 'Game.sub' = 's' }
        $null = Install-T $script:C $zip 'psx'
        Get-TTree $script:C 'psx' | Should -Be @('Game.ccd', 'Game.img', 'Game.sub')
    }

    It 'keeps both discs of a game that came in one archive' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{
            'Game (Disc 1).cue' = ($script:Cue -f 'Game (Disc 1).bin'); 'Game (Disc 1).bin' = '1'
            'Game (Disc 2).cue' = ($script:Cue -f 'Game (Disc 2).bin'); 'Game (Disc 2).bin' = '2'
        }
        $r = Install-T $script:C $zip 'psx'
        Get-TTree $script:C 'psx' | Should -Be @('Game (Disc 1).bin', 'Game (Disc 1).cue', 'Game (Disc 2).bin', 'Game (Disc 2).cue')
        @($r.Installed).Count | Should -Be 2
    }

    It 'keeps both discs when each sits in its own folder under the same names' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{
            'Disc 1/Game.cue' = ($script:Cue -f 'Game.bin'); 'Disc 1/Game.bin' = '1'
            'Disc 2/Game.cue' = ($script:Cue -f 'Game.bin'); 'Disc 2/Game.bin' = '2'
        }
        $null = Install-T $script:C $zip 'psx'
        Get-TTree $script:C 'psx' | Should -Be @('Game Title/Disc 1/Game.bin', 'Game Title/Disc 1/Game.cue', 'Game Title/Disc 2/Game.bin', 'Game Title/Disc 2/Game.cue')
    }

    It 'keeps a cue pointing at files that exist when the names have an apostrophe and an accent' {
        $name = "Dev's Gam$([char]0xE9)"
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ "$name.cue" = ($script:Cue -f "$name.bin"); "$name.bin" = 'a' }
        $r = Install-T $script:C $zip 'psx'
        $safe = "Devs Gam$([char]0xE9)"
        Get-TTree $script:C 'psx' | Should -Be @("$safe.bin", "$safe.cue")
        [System.IO.File]::ReadAllText($r.Installed[0], [System.Text.Encoding]::UTF8) | Should -BeLike "FILE `"$safe.bin`"*"
    }
}

Describe 'Several archives and split archives' {
    BeforeEach { $script:C = New-TCase }

    It 'files the game from each of two archives in one torrent' {
        $content = Join-Path $script:C.Src 'Pack'
        New-DlTestZip -Path (Join-Path $content 'One.zip') -Entries @{ 'One.nds' = 'a' }
        New-DlTestZip -Path (Join-Path $content 'Two.zip') -Entries @{ 'Two.nds' = 'b' }
        $null = Install-T $script:C $content 'nds'
        Get-TTree $script:C 'nds' | Should -Be @('One.nds', 'Two.nds')
        (Join-Path $content 'One.zip') | Should -Not -Exist
        (Join-Path $content 'Two.zip') | Should -Not -Exist
    }

    It 'unpacks the four-part rar for an xbox game' -Skip:(-not $have7z) {
        $content = Join-Path $script:C.Src 'Pack'
        New-Item -ItemType Directory -Path $content | Out-Null
        Copy-Item -Path (Join-Path $PSScriptRoot '../../fixtures/archives/*.rar') -Destination $content
        $r = Install-T $script:C $content 'xbox'
        Get-TTree $script:C 'xbox' | Should -Be @('Game (USA).iso')
        @(Get-ChildItem -LiteralPath $content -File).Count | Should -Be 0
        $r.Reason | Should -BeNullOrEmpty
    }

    It 'unpacks the four-part rar for any other console' -Skip:(-not $have7z) {
        $content = Join-Path $script:C.Src 'Pack'
        New-Item -ItemType Directory -Path $content | Out-Null
        Copy-Item -Path (Join-Path $PSScriptRoot '../../fixtures/archives/*.rar') -Destination $content
        $null = Install-T $script:C $content 'ps2'
        Get-TTree $script:C 'ps2' | Should -Be @('Game (USA).iso')
    }

    It 'leaves the parts in place when copying' -Skip:(-not $have7z) {
        $content = Join-Path $script:C.Src 'Pack'
        New-Item -ItemType Directory -Path $content | Out-Null
        Copy-Item -Path (Join-Path $PSScriptRoot '../../fixtures/archives/*.rar') -Destination $content
        $null = Install-T $script:C $content 'ps2' -Mode copy
        Get-TTree $script:C 'ps2' | Should -Be @('Game (USA).iso')
        @(Get-ChildItem -LiteralPath $content -File).Count | Should -Be 4
    }
}

Describe 'Console shapes from a zip' {
    BeforeEach { $script:C = New-TCase }

    It 'moves the folder holding PS3_GAME to ps3\<Title>.ps3' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'KH/PS3_GAME/USRDIR/EBOOT.BIN' = 'e'; 'KH/PS3_DISC.SFB' = 's' }
        $null = Install-T $script:C $zip 'ps3'
        Get-TTree $script:C 'ps3' | Should -Be @('Game Title.ps3/PS3_DISC.SFB', 'Game Title.ps3/PS3_GAME/USRDIR/EBOOT.BIN')
    }

    It 'moves the folder holding a .nsp to switch\<Title>' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'game.nsp' = 'n' }
        $null = Install-T $script:C $zip 'switch'
        Get-TTree $script:C 'switch' | Should -Be @('Game Title/game.nsp')
    }

    It 'keeps a Vita dump whole in psvita\<Title>' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'app/PCSE00001/eboot.bin' = 'e'; 'sce_sys/param.sfo' = 'p' }
        $r = Install-T $script:C $zip 'psvita'
        Get-TTree $script:C 'psvita' | Should -Be @('Game Title/app/PCSE00001/eboot.bin', 'Game Title/sce_sys/param.sfo')
        $r.SteamSync | Should -BeFalse
    }

    It 'never unpacks a .vpk, which is a zip that is the ROM itself' {
        $vpk = Join-Path $script:C.Src 'Game.vpk'
        New-DlTestZip -Path $vpk -Entries @{ 'eboot.bin' = 'e' }
        $null = Install-T $script:C $vpk 'psvita'
        Get-TTree $script:C 'psvita' | Should -Be @('Game.vpk')
    }

    It 'keeps an arcade and a dos zip zipped' {
        foreach ($folder in 'arcade', 'dos') {
            $zip = Join-Path $script:C.Src "$folder.zip"
            New-DlTestZip -Path $zip -Entries @{ 'game.rom' = 'r' }
            $r = Install-T $script:C $zip $folder
            Get-TTree $script:C $folder | Should -Be @("$folder.zip")
            $r.SteamSync | Should -BeTrue
        }
    }

    It 'moves an unpacked Xbox 360 game folder whole, with a note and no Steam sync' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'Game/default.xex' = 'x'; 'Game/Data0000' = 'd' }
        $r = Install-T $script:C $zip 'xbox360'
        Get-TTree $script:C 'xbox360' | Should -Be @('Game Title/Data0000', 'Game Title/default.xex')
        $r.ManualNote | Should -Match 'default.xex'
        $r.SteamSync | Should -BeFalse
    }

    It 'files a lone .xex flat with Steam sync, and still sends a GOD folder to xbla' {
        $xex = Join-Path $script:C.Src 'game.xex'
        [System.IO.File]::WriteAllText($xex, 'x')
        $r = Install-T $script:C $xex 'xbox360'
        Get-TTree $script:C 'xbox360' | Should -Be @('game.xex')
        $r.SteamSync | Should -BeTrue
        $god = Join-Path $script:C.Src 'God'
        New-Item -ItemType Directory -Path (Join-Path $god '00007000') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $god '00007000\ABCDEF'), 'g')
        $null = Install-T $script:C $god 'xbox360'
        (Join-Path $script:C.Roms 'xbox360\xbla\Game Title\00007000\ABCDEF') | Should -Exist
    }
}

Describe 'What stays behind' {
    BeforeEach { $script:C = New-TCase }

    It 'keeps the archive as downloaded under -NoExtract' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'Game.nds' = 'r' }
        $null = Install-T $script:C $zip 'nds' -NoExtract
        Get-TTree $script:C 'nds' | Should -Be @('Game.zip')
    }

    It 'copy mode leaves the source and its archive intact' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'Game.nds' = 'r' }
        $null = Install-T $script:C $zip 'nds' -Mode copy
        Get-TTree $script:C 'nds' | Should -Be @('Game.nds')
        $zip | Should -Exist
    }

    It 'leaves a broken zip on disk and fails with a reason' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        [System.IO.File]::WriteAllBytes($zip, [byte[]](@(0x50, 0x4B, 3, 4) + @(9) * 40))
        $r = Install-T $script:C $zip 'nds'
        $r.Reason | Should -Not -BeNullOrEmpty
        $zip | Should -Exist
        Get-TTree $script:C 'nds' | Should -Be @()
        (Join-Path $script:C.Work 'extracted') | Should -Not -Exist
    }

    It 'leaves an archive that holds no ROM on disk and fails' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'readme.txt' = 'x' }
        $r = Install-T $script:C $zip 'nds'
        $r.Reason | Should -Match 'No ROM'
        $zip | Should -Exist
        Get-TTree $script:C 'nds' | Should -Be @()
    }

    It 'keeps the archive when a file of 1 MB or more in it was not filed' {
        $zip = Join-Path $script:C.Src 'Game.zip'
        New-DlTestZip -Path $zip -Entries @{ 'Game.nds' = 'r'; 'extra.pkg' = (New-Object byte[] 1MB) }
        $r = Install-T $script:C $zip 'nds'
        $r.Reason | Should -BeNullOrEmpty
        Get-TTree $script:C 'nds' | Should -Be @('Game.nds')
        $zip | Should -Exist
    }
}
