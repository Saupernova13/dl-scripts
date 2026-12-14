BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    function script:New-TestZip {
        param([string]$Path, [hashtable]$Entries)
        $zip = [System.IO.Compression.ZipFile]::Open($Path, 'Create')
        try {
            foreach ($name in $Entries.Keys) {
                $writer = New-Object System.IO.StreamWriter($zip.CreateEntry($name).Open())
                $writer.Write($Entries[$name])
                $writer.Dispose()
            }
        } finally { $zip.Dispose() }
    }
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
        New-TestZip $script:Zip @{ 'a/one.txt' = '1'; 'a/b/two.txt' = '22'; 'top.txt' = '3' }
        $written = Expand-Test $script:Zip $script:Out
        $written.Count | Should -Be 3
        [System.IO.File]::ReadAllText((Join-Path $script:Out 'a/b/two.txt')) | Should -Be '22'
        Test-Path -LiteralPath $script:Zip | Should -BeTrue
    }

    It 'flattens, filters by extension and skips folders and macOS junk' {
        New-TestZip $script:Zip @{
            'Pack (1984)/Pack (01 of 04).cbr' = 'one'; 'Pack (1984)/Pack (02 of 04).cbz' = 'two'
            'Pack (1984)/readme.txt' = 'x'; '__MACOSX/Pack (1984)/._Pack (01 of 04).cbr' = 'junk'; 'Pack (1984)/._hidden.cbz' = 'junk'
        }
        $written = Expand-Test $script:Zip $script:Out -Filter @('.cbr', '.cbz') -Flatten
        @($written | ForEach-Object { Split-Path -Leaf $_ } | Sort-Object) | Should -Be @('Pack (01 of 04).cbr', 'Pack (02 of 04).cbz')
        @(Get-ChildItem -LiteralPath $script:Out -Recurse -File).Count | Should -Be 2
    }

    It 'skips a file that already exists with the same size and leaves it untouched' {
        New-TestZip $script:Zip @{ 'x/A.cbr' = 'abc'; 'x/B.cbr' = 'def' }
        New-Item -ItemType Directory -Path $script:Out | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $script:Out 'A.cbr'), 'ZZZ')
        $written = Expand-Test $script:Zip $script:Out -Flatten
        @($written | ForEach-Object { Split-Path -Leaf $_ }) | Should -Be @('B.cbr')
        [System.IO.File]::ReadAllText((Join-Path $script:Out 'A.cbr')) | Should -Be 'ZZZ'
    }

    It 'refuses a zip-slip entry before writing anything' {
        New-TestZip $script:Zip @{ 'fine.txt' = 'ok'; '../../evil.txt' = 'bad' }
        { Expand-Test $script:Zip $script:Out } | Should -Throw "*'../../evil.txt' would be written outside*"
        Test-Path -LiteralPath (Join-Path $script:Out 'fine.txt') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Root '../evil.txt') | Should -BeFalse
    }

    It 'refuses an absolute entry name' {
        New-TestZip $script:Zip @{ '/abs/evil.txt' = 'bad' }
        { Expand-Test $script:Zip $script:Out } | Should -Throw '*would be written outside*'
    }

    It 'cannot be escaped with a flattened traversal name, which lands inside by its file name' {
        New-TestZip $script:Zip @{ '../../evil.txt' = 'bad' }
        $written = Expand-Test $script:Zip $script:Out -Flatten
        $written | Should -Be @((Join-Path $script:Out 'evil.txt'))
    }

    It 'lists the file names of a zip, with the same filters' {
        New-TestZip $script:Zip @{ 'd/a.cbz' = '1'; 'd/b.jpg' = '2'; '__MACOSX/d/._a.cbz' = 'x' }
        @(InModuleScope DlScripts -Parameters @{ Zip = $script:Zip } { Get-DlZipEntryName -Path $Zip } | Sort-Object) | Should -Be @('d/a.cbz', 'd/b.jpg')
        @(InModuleScope DlScripts -Parameters @{ Zip = $script:Zip } { Get-DlZipEntryName -Path $Zip -Filter @('.jpg') }) | Should -Be @('d/b.jpg')
    }
}
