BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'File helpers' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'writes UTF-8 without a BOM, creating the folder' {
        $path = Join-Path $script:Root 'a/b/file.txt'
        InModuleScope DlScripts -Parameters @{ Path = $path } { Write-DlTextFile -Path $Path -Content ([string][char]0xE9) }
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $bytes | Should -Be @(0xC3, 0xA9)
    }

    It 'appends instead of replacing' {
        $path = Join-Path $script:Root 'log.txt'
        InModuleScope DlScripts -Parameters @{ Path = $path } {
            Write-DlTextFile -Path $Path -Content 'one'
            Write-DlTextFile -Path $Path -Content 'two' -Append
        }
        [System.IO.File]::ReadAllText($path) | Should -Be 'onetwo'
    }

    It 'reads a file another handle has open for writing' {
        $path = Join-Path $script:Root 'busy.txt'
        [System.IO.File]::WriteAllText($path, 'hello')
        $stream = New-Object System.IO.FileStream($path, 'Open', 'Write', 'ReadWrite')
        try {
            (InModuleScope DlScripts -Parameters @{ Path = $path } { Read-DlTextFile -Path $Path }) | Should -Be 'hello'
        } finally {
            $stream.Dispose()
        }
    }

    It 'gives 0 for a missing file and the length for a real one' {
        $path = Join-Path $script:Root 'len.bin'
        [System.IO.File]::WriteAllBytes($path, (New-Object byte[] 42))
        (InModuleScope DlScripts -Parameters @{ Path = $path } { Get-DlFileLength -Path $Path }) | Should -Be 42
        (InModuleScope DlScripts -Parameters @{ Path = "$path.nope" } { Get-DlFileLength -Path $Path }) | Should -Be 0
    }
}
