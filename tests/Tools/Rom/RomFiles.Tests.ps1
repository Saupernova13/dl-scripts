# Tests for Tools/Rom/RomFiles.ps1 - archive detection, file name safety and filing a download.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Get-RomArchiveType', 'Get-SafeRomName', 'Install-RomFromDownload', 'Move-RomToDest', 'Remove-RomEmptyDirectory', 'Expand-RomArchive', 'Find-RomFile'
    Mock -ModuleName DlScripts Write-DlLog { }
    $script:TestRoot = New-DlTestRoot

    function New-SignedFile {
        param([string]$Name, [byte[]]$Signature, [int]$Pad = 64)
        $path = Join-Path $script:TestRoot $Name
        [System.IO.File]::WriteAllBytes($path, [byte[]](@($Signature) + @(0) * $Pad))
        return $path
    }
    $script:SigZip = [byte[]](0x50, 0x4B, 0x03, 0x04)
    $script:Sig7z = [byte[]](0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C)
    $script:SigRar = [byte[]](0x52, 0x61, 0x72, 0x21, 0x1A, 0x07)
}

AfterAll { Remove-DlTestRoot $script:TestRoot }

Describe 'Archive detection' {

    It 'recognises each signature it claims to support' {
        Get-RomArchiveType -Path (New-SignedFile 'a.dat' $script:SigZip) | Should -BeExactly 'zip'
        Get-RomArchiveType -Path (New-SignedFile 'b.dat' $script:Sig7z) | Should -BeExactly '7z'
        Get-RomArchiveType -Path (New-SignedFile 'c.dat' $script:SigRar) | Should -BeExactly 'rar'
    }

    It 'does not call a raw ROM an archive, whatever it is named' {
        Get-RomArchiveType -Path (New-SignedFile 'game.iso' ([byte[]](1, 2, 3, 4))) | Should -BeExactly ''
        Get-RomArchiveType -Path (New-SignedFile 'actually-a-rom.zip' ([byte[]](0xDE, 0xAD, 0xBE, 0xEF))) | Should -BeExactly ''
    }

    It 'reports no archive for a missing or empty file' {
        Get-RomArchiveType -Path (Join-Path $script:TestRoot 'does-not-exist.7z') | Should -BeExactly ''
        $empty = Join-Path $script:TestRoot 'empty.7z'
        New-Item -ItemType File -Path $empty -Force | Out-Null
        Get-RomArchiveType -Path $empty | Should -BeExactly ''
    }
}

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

Describe 'Install-RomFromDownload' {

    BeforeEach {
        $script:Dest = Join-Path $script:TestRoot "dest-$([guid]::NewGuid().ToString('N').Substring(0,6))"
        $script:Work = Join-Path $script:TestRoot "work-$([guid]::NewGuid().ToString('N').Substring(0,6))"
        New-Item -ItemType Directory -Path $script:Dest, $script:Work -Force | Out-Null
        $global:RomSteps = @()
    }
    AfterAll { Remove-Variable RomSteps -Scope Global -ErrorAction SilentlyContinue }

    It 'files a raw ROM without extracting it, under a sanitised name' {
        $rom = Join-Path $script:Work "Lunatea's Veil.iso"
        Set-Content -LiteralPath $rom -Value 'x'
        $installed = Install-RomFromDownload -DownloadedPath $rom -RomDest $script:Dest -WorkDir $script:Work
        [System.IO.Path]::GetFileName($installed) | Should -BeExactly 'Lunateas Veil.iso'
        Test-Path -LiteralPath $installed | Should -BeTrue
    }

    It 'keeps the archive under -NoExtract' {
        $archive = New-SignedFile 'keep-me.7z' $script:Sig7z
        $installed = Install-RomFromDownload -DownloadedPath $archive -RomDest $script:Dest -WorkDir $script:Work -NoExtract
        [System.IO.Path]::GetExtension($installed) | Should -BeExactly '.7z'
    }

    It 'extracts an archive, files the biggest ROM in it and cleans up, reporting the steps in order' {
        Mock -ModuleName DlScripts Expand-RomArchive {
            New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $OutDir 'small.gba') -Value 'x'
            Set-Content -LiteralPath (Join-Path $OutDir 'Big Game.gba') -Value 'xxxxxxxxxx'
        }
        $archive = New-SignedFile 'pack.zip' $script:SigZip
        $installed = Install-RomFromDownload -DownloadedPath $archive -RomDest $script:Dest -WorkDir $script:Work -OnStep { param($s) $global:RomSteps += $s }
        [System.IO.Path]::GetFileName($installed) | Should -BeExactly 'Big Game.gba'
        $global:RomSteps | Should -Be @('extracting', 'filing')
        $archive | Should -Not -Exist
        (Join-Path $script:Work 'extracted') | Should -Not -Exist
    }

    It 'returns nothing when the archive holds no ROM' {
        Mock -ModuleName DlScripts Expand-RomArchive {
            New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $OutDir 'readme.txt') -Value 'x'
        }
        Install-RomFromDownload -DownloadedPath (New-SignedFile 'empty-pack.zip' $script:SigZip) -RomDest $script:Dest -WorkDir $script:Work | Should -BeNullOrEmpty
    }

    It 'returns null rather than throwing when the download is missing, and runs without a step callback' {
        Install-RomFromDownload -DownloadedPath (Join-Path $script:Work 'nope.iso') -RomDest $script:Dest -WorkDir $script:Work | Should -BeNullOrEmpty
        $rom = Join-Path $script:Work 'nocb.iso'
        Set-Content -LiteralPath $rom -Value 'x'
        { Install-RomFromDownload -DownloadedPath $rom -RomDest $script:Dest -WorkDir $script:Work } | Should -Not -Throw
    }

    It 'moves a .cue with its .bin and rewrites the sanitised file name inside the .cue' {
        $rom = Join-Path $script:Work "Disc's Game.cue"
        Set-Content -LiteralPath $rom -Value 'FILE "Disc''s Game.bin" BINARY'
        Set-Content -LiteralPath (Join-Path $script:Work "Disc's Game.bin") -Value 'data'
        $installed = Move-RomToDest -SourcePath $rom -DestDir $script:Dest
        (Join-Path $script:Dest 'Discs Game.bin') | Should -Exist
        (Get-Content -LiteralPath $installed -Raw) | Should -Match 'FILE "Discs Game.bin"'
    }
}
