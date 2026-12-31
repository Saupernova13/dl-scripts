# Tests for Tools/Rom/RomFiles.ps1 - file name safety, finding a game's files, filing them, sheets and leftovers.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Get-SafeRomName', 'Get-RomGameFile', 'Move-RomGame', 'Repair-RomSheet', 'Get-RomLeftover', 'Remove-RomLeftover'
    InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
    $script:TestRoot = New-DlTestRoot

    function New-TFile {
        param([string]$Path, [string]$Text = 'x')
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        [System.IO.File]::WriteAllBytes($Path, [System.Text.Encoding]::UTF8.GetBytes($Text))
        return $Path
    }
    function New-TCase {
        $root = Join-Path $script:TestRoot ([guid]::NewGuid().ToString('N').Substring(0, 8))
        return @{ Src = (Join-Path $root 'src'); Dest = (Join-Path $root 'dest') }
    }
    function Get-TNames { param($Files) return @($Files | ForEach-Object { $_.Name } | Sort-Object) }
    function Get-TTree {
        param([string]$Dir)
        return @(Get-ChildItem -LiteralPath $Dir -Recurse -File | ForEach-Object { $_.FullName.Substring($Dir.Length + 1).Replace('\', '/') } | Sort-Object)
    }
}

AfterAll { Remove-DlTestRoot $script:TestRoot }

Describe 'Filename safety' {

    It 'strips the characters that break an SRM launch command, removing rather than replacing' {
        Get-SafeRomName -Name "Klonoa 2 - Lunatea's Veil.iso" | Should -BeExactly 'Klonoa 2 - Lunateas Veil.iso'
        Get-SafeRomName -Name 'Game`name.iso' | Should -BeExactly 'Gamename.iso'
    }

    It 'strips characters Windows will not accept, collapses the whitespace and leaves a safe name alone' {
        Get-SafeRomName -Name 'A<B>C:D"E/F\G|H?I*J.iso' | Should -BeExactly 'ABCDEFGHIJ.iso'
        Get-SafeRomName -Name 'Game   ::  Name.iso' | Should -BeExactly 'Game Name.iso'
        Get-SafeRomName -Name 'Chrono Trigger (USA).zip' | Should -BeExactly 'Chrono Trigger (USA).zip'
    }
}

Describe 'Get-RomGameFile' {
    BeforeEach { $script:C = New-TCase }

    It 'takes every sheet and the tracks beside it, and nothing else' {
        $null = New-TFile (Join-Path $script:C.Src 'Game.cue'); $null = New-TFile (Join-Path $script:C.Src 'Game (Track 1).bin')
        $null = New-TFile (Join-Path $script:C.Src 'Game (Track 2).bin'); $null = New-TFile (Join-Path $script:C.Src 'readme.txt')
        $null = New-TFile (Join-Path $script:C.Src '._Game.cue'); $null = New-TFile (Join-Path $script:C.Src 'other\cover.bin')
        Get-TNames (Get-RomGameFile -Folder $script:C.Src) | Should -Be @('Game (Track 1).bin', 'Game (Track 2).bin', 'Game.cue')
    }

    It 'takes every file with the extension of the biggest ROM file, so disc 2 is kept' {
        $null = New-TFile (Join-Path $script:C.Src 'Disc 1.nds') 'xxxxxxxx'; $null = New-TFile (Join-Path $script:C.Src 'sub\Disc 2.nds') 'xx'
        $null = New-TFile (Join-Path $script:C.Src 'readme.txt') 'xxxxxxxxxxxxxxxx'; $null = New-TFile (Join-Path $script:C.Src 'extra.gba') 'x'
        Get-TNames (Get-RomGameFile -Folder $script:C.Src) | Should -Be @('Disc 1.nds', 'Disc 2.nds')
    }

    It 'is empty when nothing is a ROM' {
        $null = New-TFile (Join-Path $script:C.Src 'readme.txt')
        @(Get-RomGameFile -Folder $script:C.Src).Count | Should -Be 0
    }
}

Describe 'Move-RomGame' {
    BeforeEach { $script:C = New-TCase }

    It 'files flat under safe names, replacing a same-named file, and opens the sheet' {
        $src = New-TFile (Join-Path $script:C.Src "Lunatea's Veil.cue") 'FILE "Lunatea''s Veil.bin" BINARY'
        $null = New-TFile (Join-Path $script:C.Src "Lunatea's Veil.bin") 'new'
        $null = New-TFile (Join-Path $script:C.Dest 'Lunateas Veil.bin') 'old'
        $opens = @(Move-RomGame -File @(Get-ChildItem -LiteralPath $script:C.Src) -Root $script:C.Src -DestDir $script:C.Dest -Name 'Lunatea')
        $opens | Should -Be @((Join-Path $script:C.Dest 'Lunateas Veil.cue'))
        Get-TTree $script:C.Dest | Should -Be @('Lunateas Veil.bin', 'Lunateas Veil.cue')
        Get-Content -LiteralPath (Join-Path $script:C.Dest 'Lunateas Veil.bin') -Raw | Should -Be 'new'
        Get-Content -LiteralPath $opens[0] -Raw | Should -Be 'FILE "Lunateas Veil.bin" BINARY'
        $src | Should -Not -Exist
    }

    It 'opens every file when there is no sheet' {
        $null = New-TFile (Join-Path $script:C.Src 'a.iso'); $null = New-TFile (Join-Path $script:C.Src 'b.iso')
        @(Move-RomGame -File @(Get-ChildItem -LiteralPath $script:C.Src) -Root $script:C.Src -DestDir $script:C.Dest -Name 'G').Count | Should -Be 2
    }

    It 'gives a nameless track set a folder of its own' {
        $null = New-TFile (Join-Path $script:C.Src 'game.gdi'); $null = New-TFile (Join-Path $script:C.Src 'track01.bin')
        $null = Move-RomGame -File @(Get-ChildItem -LiteralPath $script:C.Src) -Root $script:C.Src -DestDir $script:C.Dest -Name 'My Game'
        Get-TTree $script:C.Dest | Should -Be @('My Game/game.gdi', 'My Game/track01.bin')
    }

    It 'keeps the sub-folders when two files share a name' {
        $null = New-TFile (Join-Path $script:C.Src 'Disc 1\Game.bin') '1'; $null = New-TFile (Join-Path $script:C.Src 'Disc 2\Game.bin') '2'
        $null = Move-RomGame -File @(Get-ChildItem -LiteralPath $script:C.Src -Recurse -File) -Root $script:C.Src -DestDir $script:C.Dest -Name 'My Game'
        Get-TTree $script:C.Dest | Should -Be @('My Game/Disc 1/Game.bin', 'My Game/Disc 2/Game.bin')
    }

    It 'copy mode never touches the source' {
        $src = New-TFile (Join-Path $script:C.Src 'a.iso')
        $null = Move-RomGame -File @(Get-Item -LiteralPath $src) -Root $script:C.Src -DestDir $script:C.Dest -Name 'G' -Mode copy
        $src | Should -Exist
        (Join-Path $script:C.Dest 'a.iso') | Should -Exist
    }
}

Describe 'Repair-RomSheet' {
    BeforeEach { $script:C = New-TCase }

    It 'rewrites a .gdi track name and leaves other text alone' {
        $path = New-TFile (Join-Path $script:C.Src 'a.gdi') "3`r`n1 0 4 2352 `"it's.bin`" 0`r`n"
        Repair-RomSheet -Path $path
        [System.IO.File]::ReadAllText($path) | Should -Be "3`r`n1 0 4 2352 `"its.bin`" 0`r`n"
    }

    It 'keeps a Latin-1 sheet in Latin-1' {
        $path = Join-Path $script:C.Src 'l.cue'
        New-Item -ItemType Directory -Path $script:C.Src -Force | Out-Null
        $latin = [System.Text.Encoding]::GetEncoding(28591)
        [System.IO.File]::WriteAllBytes($path, $latin.GetBytes("FILE `"Caf$([char]0xE9)'s.bin`" BINARY"))
        Repair-RomSheet -Path $path
        $latin.GetString([System.IO.File]::ReadAllBytes($path)) | Should -Be "FILE `"Caf$([char]0xE9)s.bin`" BINARY"
    }

    It 'does not rewrite a sheet that needs no change' {
        $path = New-TFile (Join-Path $script:C.Src 'ok.cue') 'FILE "ok.bin" BINARY'
        $before = (Get-Item -LiteralPath $path).LastWriteTimeUtc
        Start-Sleep -Milliseconds 50
        Repair-RomSheet -Path $path
        (Get-Item -LiteralPath $path).LastWriteTimeUtc | Should -Be $before
    }
}

Describe 'Leftovers' {
    BeforeEach { $script:C = New-TCase }

    It 'deletes a folder holding only small files' {
        $null = New-TFile (Join-Path $script:C.Src 'readme.nfo')
        Remove-RomLeftover -Path $script:C.Src | Should -BeExactly ''
        $script:C.Src | Should -Not -Exist
    }

    It 'keeps a folder with a file of 1 MB or more and names it' {
        $big = Join-Path $script:C.Src 'extra.pkg'
        New-Item -ItemType Directory -Path $script:C.Src -Force | Out-Null
        [System.IO.File]::WriteAllBytes($big, (New-Object byte[] 1MB))
        $note = Remove-RomLeftover -Path $script:C.Src
        $note | Should -Match '1 file\(s\) were not filed and are kept in .*: extra.pkg'
        $big | Should -Exist
    }

    It 'finds nothing in a folder that is missing' {
        @(Get-RomLeftover -Path (Join-Path $script:C.Src 'nope')).Count | Should -Be 0
    }
}
