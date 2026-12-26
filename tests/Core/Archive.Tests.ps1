# Tests for Core/Archive.ps1: zip reading and writing, and archive detection, volumes, sets and unpacking.

Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
Import-DlModuleForTest
# Decided at discovery: the 7-Zip tests are skipped on a machine without it.
$have7z = & (Get-Module DlScripts) { try { [void](Find-DlNativeTool -Name '7z'); $true } catch { $false } }

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Get-DlArchiveType', 'Get-DlArchiveVolume', 'Get-DlArchiveSet', 'Expand-DlArchive'
    Mock -ModuleName DlScripts Write-DlLog { }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    function script:Expand-Test {
        param([string]$Zip, [string]$Destination, [string[]]$Filter, [switch]$Flatten)
        $written = InModuleScope DlScripts -Parameters @{ Zip = $Zip; Destination = $Destination; Filter = $Filter; Flatten = $Flatten } {
            Expand-DlZipArchive -Path $Zip -Destination $Destination -Filter $Filter -Flatten:$Flatten
        }
        return @($written | ForEach-Object { $_ })
    }
}

Describe 'Expand-DlZipArchive' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Out = Join-Path $script:Root 'out'
        $script:Zip = Join-Path $script:Root 'pack.zip'
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'keeps the folder layout by default and returns the files it wrote' {
        New-DlTestZip $script:Zip @{ 'a/one.txt' = '1'; 'a/b/two.txt' = '22'; 'top.txt' = '3' }
        $written = Expand-Test $script:Zip $script:Out
        $written.Count | Should -Be 3
        [System.IO.File]::ReadAllText((Join-Path $script:Out 'a/b/two.txt')) | Should -Be '22'
        Test-Path -LiteralPath $script:Zip | Should -BeTrue
    }

    It 'flattens, filters by extension and skips folders and macOS junk' {
        New-DlTestZip $script:Zip @{
            'Pack (1984)/Pack (01 of 04).cbr' = 'one'; 'Pack (1984)/Pack (02 of 04).cbz' = 'two'
            'Pack (1984)/readme.txt' = 'x'; '__MACOSX/Pack (1984)/._Pack (01 of 04).cbr' = 'junk'; 'Pack (1984)/._hidden.cbz' = 'junk'
        }
        $written = Expand-Test $script:Zip $script:Out -Filter @('.cbr', '.cbz') -Flatten
        @($written | ForEach-Object { Split-Path -Leaf $_ } | Sort-Object) | Should -Be @('Pack (01 of 04).cbr', 'Pack (02 of 04).cbz')
        @(Get-ChildItem -LiteralPath $script:Out -Recurse -File).Count | Should -Be 2
    }

    It 'skips a file that already exists with the same size and leaves it untouched' {
        New-DlTestZip $script:Zip @{ 'x/A.cbr' = 'abc'; 'x/B.cbr' = 'def' }
        New-Item -ItemType Directory -Path $script:Out | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $script:Out 'A.cbr'), 'ZZZ')
        $written = Expand-Test $script:Zip $script:Out -Flatten
        @($written | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('B.cbr')
        [System.IO.File]::ReadAllText((Join-Path $script:Out 'A.cbr')) | Should -Be 'ZZZ'
    }

    It 'refuses a zip-slip entry before writing anything' {
        New-DlTestZip $script:Zip @{ 'fine.txt' = 'ok'; '../../evil.txt' = 'bad' }
        { Expand-Test $script:Zip $script:Out } | Should -Throw "*'../../evil.txt' would be written outside*"
        Test-Path -LiteralPath (Join-Path $script:Out 'fine.txt') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Root '../evil.txt') | Should -BeFalse
    }

    It 'refuses an absolute entry name' {
        New-DlTestZip $script:Zip @{ '/abs/evil.txt' = 'bad' }
        { Expand-Test $script:Zip $script:Out } | Should -Throw '*would be written outside*'
    }

    It 'cannot be escaped with a flattened traversal name, which lands inside by its file name' {
        New-DlTestZip $script:Zip @{ '../../evil.txt' = 'bad' }
        $written = Expand-Test $script:Zip $script:Out -Flatten
        $written | Should -Be @((Join-Path $script:Out 'evil.txt'))
    }
}

Describe 'Save-DlZipArchive' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Zip = Join-Path $script:Root 'out/Series Ch.001.cbz'
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'writes the entries in order, stored, creates the folder and leaves no .part' {
        $entries = [ordered]@{ 'ComicInfo.xml' = [byte[]](60, 62); '001.png' = [byte[]](1, 2, 3); '002.jpg' = [byte[]](4, 5) }
        InModuleScope DlScripts -Parameters @{ Zip = $script:Zip; Entries = $entries } { Save-DlZipArchive -Path $Zip -Entries $Entries -Store }
        Test-Path -LiteralPath "$($script:Zip).part" | Should -BeFalse
        $zip = [System.IO.Compression.ZipFile]::OpenRead($script:Zip)
        try {
            @($zip.Entries.FullName) | Should -Be @('ComicInfo.xml', '001.png', '002.jpg')
            $entry = $zip.Entries[1]
            $entry.CompressedLength | Should -BeLessOrEqual ($entry.Length + 16)
            $memory = New-Object System.IO.MemoryStream
            $stream = $entry.Open(); $stream.CopyTo($memory); $stream.Dispose()
            @($memory.ToArray()) | Should -Be @(1, 2, 3)
        } finally { $zip.Dispose() }
    }

    It 'compresses by default' {
        $entries = [ordered]@{ 'a.txt' = [System.Text.Encoding]::ASCII.GetBytes(('x' * 5000)) }
        InModuleScope DlScripts -Parameters @{ Zip = $script:Zip; Entries = $entries } { Save-DlZipArchive -Path $Zip -Entries $Entries }
        $zip = [System.IO.Compression.ZipFile]::OpenRead($script:Zip)
        try { $zip.Entries[0].CompressedLength | Should -BeLessThan 200 } finally { $zip.Dispose() }
    }

    It 'removes the .part and writes nothing when an entry has no data' {
        $entries = [ordered]@{ '001.png' = [byte[]](1); '002.png' = $null }
        { InModuleScope DlScripts -Parameters @{ Zip = $script:Zip; Entries = $entries } { Save-DlZipArchive -Path $Zip -Entries $Entries } } | Should -Throw "*'002.png' has no data*"
        Test-Path -LiteralPath "$($script:Zip).part" | Should -BeFalse
        Test-Path -LiteralPath $script:Zip | Should -BeFalse
    }

    It 'replaces an existing file' {
        New-Item -ItemType Directory -Path (Split-Path $script:Zip) | Out-Null
        [System.IO.File]::WriteAllBytes($script:Zip, [byte[]](9, 9))
        $entries = [ordered]@{ 'a.txt' = [byte[]](1) }
        InModuleScope DlScripts -Parameters @{ Zip = $script:Zip; Entries = $entries } { Save-DlZipArchive -Path $Zip -Entries $Entries }
        $zip = [System.IO.Compression.ZipFile]::OpenRead($script:Zip)
        try { @($zip.Entries.FullName) | Should -Be @('a.txt') } finally { $zip.Dispose() }
    }
}

Describe 'Archive detection' {
    BeforeAll {
        $script:Sigs = @{ 'a.dat' = [byte[]](0x50, 0x4B, 0x03, 0x04); 'b.dat' = [byte[]](0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C); 'c.dat' = [byte[]](0x52, 0x61, 0x72, 0x21, 0x1A, 0x07) }
    }
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'recognises zip, 7z and rar by signature' {
        $types = @{ 'a.dat' = 'zip'; 'b.dat' = '7z'; 'c.dat' = 'rar' }
        foreach ($name in $types.Keys) {
            $path = Join-Path $script:Root $name
            [System.IO.File]::WriteAllBytes($path, [byte[]](@($script:Sigs[$name]) + @(0) * 64))
            Get-DlArchiveType -Path $path | Should -BeExactly $types[$name]
        }
    }

    It 'does not call a raw ROM an archive, whatever it is named' {
        $path = Join-Path $script:Root 'actually-a-rom.zip'
        [System.IO.File]::WriteAllBytes($path, [byte[]](0xDE, 0xAD, 0xBE, 0xEF))
        Get-DlArchiveType -Path $path | Should -BeExactly ''
    }

    It 'reports no archive for a missing or empty file' {
        Get-DlArchiveType -Path (Join-Path $script:Root 'does-not-exist.7z') | Should -BeExactly ''
        $empty = Join-Path $script:Root 'empty.7z'
        New-Item -ItemType File -Path $empty -Force | Out-Null
        Get-DlArchiveType -Path $empty | Should -BeExactly ''
    }
}

Describe 'Get-DlArchiveVolume' {
    It 'names the archive and the place of each volume' {
        $cases = @(
            @('Game.part2.rar', 'Game.rar', 2), @('Game.rar', 'Game.rar', 1), @('Game.r00', 'Game.rar', 2), @('Game.R12', 'Game.rar', 14),
            @('Game.7z.002', 'Game.7z', 2), @('Game.zip.001', 'Game.zip', 1), @('Game.iso', 'Game.iso', 1)
        )
        foreach ($case in $cases) {
            $volume = Get-DlArchiveVolume -Name $case[0]
            $volume.Key | Should -BeExactly $case[1]
            $volume.Number | Should -Be $case[2]
        }
    }
}

Describe 'Get-DlArchiveSet' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is one set for the four parts of a split rar, listed in order' {
        Copy-Item -Path (Join-Path $PSScriptRoot '../fixtures/archives/*.rar') -Destination $script:Root
        $sets = @(Get-DlArchiveSet -Path $script:Root)
        $sets.Count | Should -Be 1
        Split-Path -Leaf $sets[0].First | Should -BeExactly 'game.part1.rar'
        @($sets[0].Files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('game.part1.rar', 'game.part2.rar', 'game.part3.rar', 'game.part4.rar')
    }

    It 'groups old-style .rar/.r00/.r01 and .7z.001/.002 volumes, each only when its first volume is an archive' {
        $rar = [byte[]](0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0)
        $sevenZip = [byte[]](0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0)
        foreach ($name in 'a.rar', 'a.r00', 'a.r01') { [System.IO.File]::WriteAllBytes((Join-Path $script:Root $name), $rar) }
        foreach ($name in 'b.7z.001', 'b.7z.002') { [System.IO.File]::WriteAllBytes((Join-Path $script:Root $name), $sevenZip) }
        [System.IO.File]::WriteAllBytes((Join-Path $script:Root 'c.7z.001'), [byte[]](1, 2, 3))
        $sets = @(Get-DlArchiveSet -Path $script:Root)
        @($sets | ForEach-Object { Split-Path -Leaf $_.First }) | Should -Be @('a.rar', 'b.7z.001')
        @($sets[0].Files | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('a.rar', 'a.r00', 'a.r01')
        @($sets[1].Files).Count | Should -Be 2
    }

    It 'finds a lone zip given as a file, and nothing in a folder without archives' {
        $zip = Join-Path $script:Root 'one.zip'
        New-DlTestZip -Path $zip -Entries @{ 'a.txt' = 'x' }
        @(Get-DlArchiveSet -Path $zip).Count | Should -Be 1
        $empty = Join-Path $script:Root 'plain'
        New-Item -ItemType Directory -Path $empty | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $empty 'game.iso'), [byte[]](1, 2, 3))
        @(Get-DlArchiveSet -Path $empty).Count | Should -Be 0
    }
}

Describe 'Expand-DlArchive' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'unpacks a split rar given its first part' -Skip:(-not $have7z) {
        Copy-Item -Path (Join-Path $PSScriptRoot '../fixtures/archives/*.rar') -Destination $script:Root
        $out = Join-Path $script:Root 'out'
        Expand-DlArchive -Path (Join-Path $script:Root 'game.part1.rar') -Destination $out
        (Get-Item -LiteralPath (Join-Path $out 'Game (USA).iso')).Length | Should -Be 2600
    }

    It 'unpacks a zip' {
        $zip = Join-Path $script:Root 'pack.zip'
        New-DlTestZip -Path $zip -Entries @{ 'd/a.txt' = 'hello' }
        Expand-DlArchive -Path $zip -Destination (Join-Path $script:Root 'out')
        Get-Content -LiteralPath (Join-Path $script:Root 'out/d/a.txt') -Raw | Should -Be 'hello'
    }

    It 'names the tool that failed when the archive is damaged' -Skip:(-not $have7z) {
        $bad = Join-Path $script:Root 'bad.rar'
        [System.IO.File]::WriteAllBytes($bad, [byte[]](@(0x52, 0x61, 0x72, 0x21, 0x1A, 0x07) + @(7) * 40))
        { Expand-DlArchive -Path $bad -Destination (Join-Path $script:Root 'out') } | Should -Throw '* exited with code*'
    }

    It 'gives a rar to unrar where it is on PATH, and a zip still to 7-Zip' {
        Mock -ModuleName DlScripts Get-Command { [pscustomobject]@{ Source = '/usr/bin/unrar' } } -ParameterFilter { $Name -eq 'unrar' }
        Mock -ModuleName DlScripts Find-DlNativeTool { "/usr/bin/$Name" }
        Mock -ModuleName DlScripts Invoke-DlNativeTool { [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
        $out = Join-Path $script:Root 'out'
        $rar = Join-Path $PSScriptRoot '../fixtures/archives/game.part1.rar'
        $zip = Join-Path $script:Root 'a.zip'
        New-DlTestZip -Path $zip -Entries @{ 'a.txt' = 'x' }
        Expand-DlArchive -Path $rar -Destination $out
        Expand-DlArchive -Path $zip -Destination $out
        Should -Invoke -ModuleName DlScripts Invoke-DlNativeTool -Times 1 -Exactly -ParameterFilter {
            $Path -eq '/usr/bin/unrar' -and $ArgumentList[-2] -eq $rar -and $ArgumentList[-1] -eq ($out + [System.IO.Path]::DirectorySeparatorChar)
        }
        Should -Invoke -ModuleName DlScripts Invoke-DlNativeTool -Times 1 -Exactly -ParameterFilter { $Path -eq '/usr/bin/7z' }
    }

    It 'throws for a file that is not an archive' {
        $path = Join-Path $script:Root 'game.iso'
        [System.IO.File]::WriteAllBytes($path, [byte[]](1, 2, 3, 4))
        { Expand-DlArchive -Path $path -Destination (Join-Path $script:Root 'out') } | Should -Throw "'game.iso' is not a zip, 7z or rar archive."
    }
}
