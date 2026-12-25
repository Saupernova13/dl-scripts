# Tests for Tools/Rom/RomTorrentInstall.ps1 - how a finished torrent is filed per console. Strategies run against
# real temp folders; 7-Zip is mocked. Nothing touches qBittorrent or a real library.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Invoke-TorrentInstall', 'Get-TorrentInstallRule'
    Mock -ModuleName DlScripts Write-DlLog { }

    $script:Scratch = New-DlTestRoot

    function New-TFile {
        param([string]$Path, [int]$Size = 10, [byte[]]$Bytes = $null)
        $dir = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if (-not $Bytes) { $Bytes = [byte[]](1..$Size | ForEach-Object { 65 }) }
        [System.IO.File]::WriteAllBytes($Path, $Bytes)
        return $Path
    }
    # A file with a zip signature: the archive test reads the header, never the extension.
    function New-TZip { param([string]$Path) return (New-TFile -Path $Path -Bytes ([byte[]](0x50, 0x4B, 3, 4, 0, 0, 0, 0))) }
    function New-TCase {
        $root = Join-Path $script:Scratch ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $c = @{ Root = $root; Src = (Join-Path $root 'src'); Roms = (Join-Path $root 'roms'); Work = (Join-Path $root 'work') }
        New-Item -ItemType Directory -Path $c.Src, $c.Roms -Force | Out-Null
        return $c
    }
    function Install-T {
        param($Case, [string]$Content, [string]$Folder, [string]$Title = 'Game Title', [string]$Mode = 'move')
        return (Invoke-TorrentInstall -ContentPath $Content -RomDest (Join-Path $Case.Roms $Folder) -Title $Title `
                -Folder $Folder -Mode $Mode -WorkDir $Case.Work)
    }
}

AfterAll { Remove-DlTestRoot $script:Scratch }

Describe 'Torrent install rules' {

    It 'names only strategies that exist' {
        InModuleScope DlScripts {
            foreach ($key in $script:TORRENT_INSTALL_RULES.Keys) {
                $rule = $script:TORRENT_INSTALL_RULES[$key]
                $script:TORRENT_INSTALL_STRATEGIES.ContainsKey($rule.Strategy) | Should -BeTrue -Because $key
                if ($rule.ContainsKey('Then')) { $script:TORRENT_INSTALL_STRATEGIES.ContainsKey($rule.Then) | Should -BeTrue -Because "$key Then" }
            }
            foreach ($name in $script:TORRENT_INSTALL_STRATEGIES.Values) {
                Get-Command -Name $name -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
            }
        }
    }

    It 'covers every Telegram-only console and falls back to generic for the rest' {
        InModuleScope DlScripts {
            foreach ($folder in 'switch', 'n3ds', 'ps3', 'xbox360', 'xbox', 'wiiu', 'psvita', 'ps4', 'ps5') {
                $script:TORRENT_INSTALL_RULES.ContainsKey($folder) | Should -BeTrue -Because $folder
            }
            foreach ($folder in 'nds', 'psx', 'ps2', 'psp', 'gc', 'wii', 'dreamcast', 'unknown') {
                (Get-TorrentInstallRule -Folder $folder).Strategy | Should -Be 'generic' -Because $folder
            }
        }
    }

    It 'marks the manual consoles as not Steam-syncable' {
        InModuleScope DlScripts {
            foreach ($folder in 'psvita', 'ps4', 'ps5') {
                $script:TORRENT_INSTALL_RULES[$folder].SteamSync | Should -BeFalse
                $script:TORRENT_INSTALL_RULES[$folder].Note | Should -Not -BeNullOrEmpty
            }
        }
    }
}

Describe 'Install strategies' {

    BeforeEach { $script:C = New-TCase }

    Context 'switch' {
        It 'moves a folder whole to switch\<Title>, updates and DLC together' {
            $content = Join-Path $script:C.Src 'Zelda.Folder'
            $null = New-TFile (Join-Path $content 'base.nsp'); $null = New-TFile (Join-Path $content 'update.nsp')
            $null = New-TFile (Join-Path $content 'DLC\dlc1.nsp')
            $r = Install-T $script:C $content 'switch' "Zelda: Tears"
            $dest = Join-Path (Join-Path $script:C.Roms 'switch') 'Zelda Tears'
            $r.Installed | Should -Be @($dest)
            $r.SteamSync | Should -BeTrue
            $r.ManualNote | Should -BeNullOrEmpty
            (Join-Path $dest 'DLC\dlc1.nsp') | Should -Exist
            $content | Should -Not -Exist
        }
        It 'files a lone .nsp flat into switch\' {
            $f = New-TFile (Join-Path $script:C.Src 'game.nsp')
            $r = Install-T $script:C $f 'switch'
            $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'switch') 'game.nsp'))
            $f | Should -Not -Exist
        }
        It 'refuses a folder with no switch files and leaves it where it is' {
            $content = Join-Path $script:C.Src 'Odd'
            $null = New-TFile (Join-Path $content 'readme.txt')
            $r = Install-T $script:C $content 'switch'
            @($r.Installed).Count | Should -Be 0
            $r.Reason | Should -Match '\.nsp'
            (Join-Path $content 'readme.txt') | Should -Exist
        }
    }

    Context 'n3ds' {
        It 'files game files flat into n3ds\ from any depth' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'A.3ds'); $null = New-TFile (Join-Path $content 'sub\B.3dsx')
            $null = New-TFile (Join-Path $content 'readme.txt')
            $r = Install-T $script:C $content 'n3ds'
            $dir = Join-Path $script:C.Roms 'n3ds'
            @($r.Installed).Count | Should -Be 2
            (Join-Path $dir 'A.3ds') | Should -Exist
            (Join-Path $dir 'B.3dsx') | Should -Exist
            $r.ManualNote | Should -BeNullOrEmpty
        }
        It 'extracts an archive when it holds the game (move mode consumes the archive)' {
            Mock -ModuleName DlScripts Expand-DlArchive {
                New-Item -ItemType Directory -Path $Destination -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $Destination 'Inner.3ds') -Value 'x'
            }
            $content = Join-Path $script:C.Src 'Pack'
            $zip = New-TZip (Join-Path $content 'Game.zip')
            $r = Install-T $script:C $content 'n3ds'
            $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'n3ds') 'Inner.3ds'))
            $zip | Should -Not -Exist
            Should -Invoke -ModuleName DlScripts Expand-DlArchive -Times 1
        }
        It 'keeps the archive when copying' {
            Mock -ModuleName DlScripts Expand-DlArchive {
                New-Item -ItemType Directory -Path $Destination -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $Destination 'Inner.3ds') -Value 'x'
            }
            $zip = New-TZip (Join-Path $script:C.Src 'Pack\Game.zip')
            $r = Install-T $script:C (Join-Path $script:C.Src 'Pack') 'n3ds' -Mode copy
            (Join-Path (Join-Path $script:C.Roms 'n3ds') 'Inner.3ds') | Should -Exist
            $zip | Should -Exist
        }
        It 'files a .cia-only torrent and says to install it in Azahar' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'Game.cia')
            $r = Install-T $script:C $content 'n3ds'
            @($r.Installed).Count | Should -Be 1
            $r.ManualNote | Should -Match 'Azahar'
            $r.SteamSync | Should -BeTrue
        }
        It 'gives no note when a .cia comes with a playable file' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'Game.cia'); $null = New-TFile (Join-Path $content 'Game.3ds')
            (Install-T $script:C $content 'n3ds').ManualNote | Should -BeNullOrEmpty
        }
    }

    Context 'ps3' {
        It 'moves the directory holding PS3_GAME to ps3\<Title>.ps3' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'KH\PS3_GAME\USRDIR\EBOOT.BIN')
            $null = New-TFile (Join-Path $content 'KH\PS3_DISC.SFB')
            $null = New-TFile (Join-Path $content 'notes.txt')
            $r = Install-T $script:C $content 'ps3' 'Kingdom Hearts HD II.5 Remix (BLES02070 - Eng)'
            $dest = Join-Path (Join-Path $script:C.Roms 'ps3') 'Kingdom Hearts HD II.5 Remix (BLES02070 - Eng).ps3'
            $r.Installed | Should -Be @($dest)
            (Join-Path $dest 'PS3_GAME\USRDIR\EBOOT.BIN') | Should -Exist
            $r.SteamSync | Should -BeTrue
            (Join-Path $content 'notes.txt') | Should -Exist
        }
        It 'uses the content folder itself when it is the game dir' {
            $content = Join-Path $script:C.Src 'Game'
            $null = New-TFile (Join-Path $content 'PS3_GAME\USRDIR\EBOOT.BIN')
            $r = Install-T $script:C $content 'ps3' 'Game'
            (Join-Path (Join-Path (Join-Path $script:C.Roms 'ps3') 'Game.ps3') 'PS3_GAME\USRDIR\EBOOT.BIN') | Should -Exist
        }
        It 'falls back to manual for a .pkg: kept under ps3\<Title>\, no Steam sync, with a note' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'Game.pkg')
            $r = Install-T $script:C $content 'ps3' 'Game'
            $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'ps3') 'Game'))
            $r.SteamSync | Should -BeFalse
            $r.ManualNote | Should -Match 'RPCS3'
            (Join-Path $r.Installed[0] 'Game.pkg') | Should -Exist
        }
        It 'fails when there is neither a game dir nor a .pkg/.iso' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'readme.txt')
            $r = Install-T $script:C $content 'ps3'
            @($r.Installed).Count | Should -Be 0
            $r.Reason | Should -Match 'PS3_GAME'
            (Join-Path $content 'readme.txt') | Should -Exist
        }
    }

    Context 'xbox360 and xbox' {
        It 'files an .iso flat into xbox360\' {
            $f = New-TFile (Join-Path $script:C.Src 'Pack\Halo.iso')
            $r = Install-T $script:C (Join-Path $script:C.Src 'Pack') 'xbox360'
            $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'xbox360') 'Halo.iso'))
        }
        It 'moves a GOD/XBLA folder to xbox360\xbla\<Title>' {
            $content = Join-Path $script:C.Src 'Arcade'
            $null = New-TFile (Join-Path $content '00007000\ABCDEF')
            $r = Install-T $script:C $content 'xbox360' 'Arcade Game'
            $dest = Join-Path (Join-Path (Join-Path $script:C.Roms 'xbox360') 'xbla') 'Arcade Game'
            $r.Installed | Should -Be @($dest)
            (Join-Path $dest '00007000\ABCDEF') | Should -Exist
            $r.SteamSync | Should -BeTrue
        }
        It 'files an .iso flat into xbox\' {
            $f = New-TFile (Join-Path $script:C.Src 'Halo.iso')
            (Install-T $script:C $f 'xbox').Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'xbox') 'Halo.iso'))
        }
        It 'fails on an xbox torrent with no .iso' {
            $null = New-TFile (Join-Path $script:C.Src 'Pack\readme.txt')
            @((Install-T $script:C (Join-Path $script:C.Src 'Pack') 'xbox').Installed).Count | Should -Be 0
        }
    }

    Context 'wiiu' {
        It 'files a .wua flat into wiiu\' {
            $null = New-TFile (Join-Path $script:C.Src 'Pack\Mario.wua')
            $r = Install-T $script:C (Join-Path $script:C.Src 'Pack') 'wiiu'
            $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'wiiu') 'Mario.wua'))
        }
        It 'moves the parent of code\*.rpx to wiiu\<Title>' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'Game\code\app.rpx')
            $null = New-TFile (Join-Path $content 'Game\content\a.bin'); $null = New-TFile (Join-Path $content 'Game\meta\meta.xml')
            $r = Install-T $script:C $content 'wiiu' 'Mario Kart 8'
            $dest = Join-Path (Join-Path $script:C.Roms 'wiiu') 'Mario Kart 8'
            $r.Installed | Should -Be @($dest)
            (Join-Path $dest 'code\app.rpx') | Should -Exist
            (Join-Path $dest 'content\a.bin') | Should -Exist
        }
        It 'fails with neither' {
            $null = New-TFile (Join-Path $script:C.Src 'Pack\readme.txt')
            @((Install-T $script:C (Join-Path $script:C.Src 'Pack') 'wiiu').Installed).Count | Should -Be 0
        }
    }

    Context 'manual consoles' {
        It 'keeps a <f> folder under <f>\<Title>\ with its note and no Steam sync' -ForEach @(
            @{ f = 'psvita'; note = 'Vita3K' }, @{ f = 'ps4'; note = 'shadPS4' }, @{ f = 'ps5'; note = 'reference' }
        ) {
            $content = Join-Path $script:C.Src 'Dump'
            $null = New-TFile (Join-Path $content 'app\PCSE00001\eboot.bin')
            $r = Install-T $script:C $content $f 'Some Game'
            $dest = Join-Path (Join-Path $script:C.Roms $f) 'Some Game'
            $r.Installed | Should -Be @($dest)
            $r.SteamSync | Should -BeFalse
            $r.ManualNote | Should -Match $note
            (Join-Path $dest 'app\PCSE00001\eboot.bin') | Should -Exist
        }
        It 'files a lone file flat' {
            $f = New-TFile (Join-Path $script:C.Src 'game.pkg')
            (Install-T $script:C $f 'ps4').Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'ps4') 'game.pkg'))
        }
    }

    Context 'generic' {
        It 'unpacks a single archive file through the web pipeline filing' {
            Mock -ModuleName DlScripts Expand-DlArchive {
                New-Item -ItemType Directory -Path $Destination -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $Destination 'Game.nds') -Value 'rom'
            }
            $zip = New-TZip (Join-Path $script:C.Src 'Game.zip')
            $r = Install-T $script:C $zip 'nds'
            $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'nds') 'Game.nds'))
            $r.SteamSync | Should -BeTrue
            $zip | Should -Not -Exist
        }
        It 'files a raw ROM file' {
            $f = New-TFile (Join-Path $script:C.Src 'Game.nds')
            (Install-T $script:C $f 'nds').Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'nds') 'Game.nds'))
        }
        It 'uses the one archive in a folder' {
            Mock -ModuleName DlScripts Expand-DlArchive {
                New-Item -ItemType Directory -Path $Destination -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $Destination 'Game.gba') -Value 'rom'
            }
            $null = New-TZip (Join-Path $script:C.Src 'Pack\Game.zip'); $null = New-TFile (Join-Path $script:C.Src 'Pack\readme.txt')
            $r = Install-T $script:C (Join-Path $script:C.Src 'Pack') 'gba'
            $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'gba') 'Game.gba'))
        }
        It 'files a .cue with its .bin together' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'Game.cue') -Size 5; $null = New-TFile (Join-Path $content 'Game.bin') -Size 500
            $null = New-TFile (Join-Path $content 'readme.txt')
            $r = Install-T $script:C $content 'psx'
            $dir = Join-Path $script:C.Roms 'psx'
            (Join-Path $dir 'Game.cue') | Should -Exist
            (Join-Path $dir 'Game.bin') | Should -Exist
            (Join-Path $dir 'readme.txt') | Should -Not -Exist
        }
        It 'picks the largest ROM file otherwise' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'small.nds') -Size 10; $null = New-TFile (Join-Path $content 'big.nds') -Size 100
            $r = Install-T $script:C $content 'nds'
            $r.Installed | Should -Be @((Join-Path (Join-Path $script:C.Roms 'nds') 'big.nds'))
            (Join-Path $content 'small.nds') | Should -Exist
        }
        It 'fails when nothing in the folder is a ROM and leaves the data in place' {
            $null = New-TFile (Join-Path $script:C.Src 'Pack\readme.txt')
            $r = Install-T $script:C (Join-Path $script:C.Src 'Pack') 'nds'
            @($r.Installed).Count | Should -Be 0
            $r.Reason | Should -Match 'No ROM'
            (Join-Path $script:C.Src 'Pack\readme.txt') | Should -Exist
        }
    }

    Context 'destinations and modes' {
        It 'never overwrites a folder: a taken name gets " (2)", then " (3)"' {
            $dir = Join-Path $script:C.Roms 'switch'
            $null = New-TFile (Join-Path $dir 'Game Title\old.nsp')
            $null = New-TFile (Join-Path $script:C.Src 'a\x.nsp')
            $r = Install-T $script:C (Join-Path $script:C.Src 'a') 'switch'
            $r.Installed | Should -Be @((Join-Path $dir 'Game Title (2)'))
            $null = New-TFile (Join-Path $script:C.Src 'b\x.nsp')
            (Install-T $script:C (Join-Path $script:C.Src 'b') 'switch').Installed | Should -Be @((Join-Path $dir 'Game Title (3)'))
            (Join-Path $dir 'Game Title\old.nsp') | Should -Exist
        }
        It 'never overwrites a flat file' {
            $dir = Join-Path $script:C.Roms 'xbox'
            $old = New-TFile (Join-Path $dir 'Halo.iso') -Size 3
            $f = New-TFile (Join-Path $script:C.Src 'Halo.iso') -Size 9
            $r = Install-T $script:C $f 'xbox'
            $r.Installed | Should -Be @((Join-Path $dir 'Halo (2).iso'))
            (Get-Item $old).Length | Should -Be 3
        }
        It 'puts a numbered suffix before the .ps3 extension' {
            $dir = Join-Path $script:C.Roms 'ps3'
            $null = New-TFile (Join-Path $dir 'G.ps3\PS3_GAME\x')
            $null = New-TFile (Join-Path $script:C.Src 'Pack\PS3_GAME\USRDIR\EBOOT.BIN')
            (Install-T $script:C (Join-Path $script:C.Src 'Pack') 'ps3' 'G').Installed | Should -Be @((Join-Path $dir 'G (2).ps3'))
        }
        It 'copy mode leaves the source intact' {
            $content = Join-Path $script:C.Src 'Pack'
            $null = New-TFile (Join-Path $content 'base.nsp')
            $r = Install-T $script:C $content 'switch' 'Game' -Mode copy
            (Join-Path $r.Installed[0] 'base.nsp') | Should -Exist
            (Join-Path $content 'base.nsp') | Should -Exist
        }
        It 'copy mode leaves a flat source file and a generic source intact' {
            $f = New-TFile (Join-Path $script:C.Src 'a.nsp')
            $null = Install-T $script:C $f 'switch' -Mode copy
            $f | Should -Exist
            $g = New-TFile (Join-Path $script:C.Src 'Game.nds')
            $r = Install-T $script:C $g 'nds' -Mode copy
            $g | Should -Exist
            $r.Installed[0] | Should -Exist
            $c = Join-Path $script:C.Src 'Disc'
            $null = New-TFile (Join-Path $c 'D.cue') -Size 5; $null = New-TFile (Join-Path $c 'D.bin') -Size 50
            $null = Install-T $script:C $c 'psx' -Mode copy
            (Join-Path $c 'D.cue') | Should -Exist
            (Join-Path $c 'D.bin') | Should -Exist
            (Join-Path (Join-Path $script:C.Roms 'psx') 'D.bin') | Should -Exist
        }
        It 'reports missing content instead of throwing' {
            $r = Install-T $script:C (Join-Path $script:C.Src 'gone') 'switch'
            @($r.Installed).Count | Should -Be 0
            $r.Reason | Should -Match 'not found'
        }
    }
}

# --- Worker -----------------------------------------------------------------------------------
