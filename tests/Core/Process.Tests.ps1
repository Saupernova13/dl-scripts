BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Find-DlNativeTool' {
    It 'finds a tool on PATH' {
        $powerShell = InModuleScope DlScripts { Get-DlPowerShellPath }
        $name = [System.IO.Path]::GetFileNameWithoutExtension($powerShell)
        $found = InModuleScope DlScripts -Parameters @{ Name = $name } { Find-DlNativeTool -Name $Name }
        [System.IO.Path]::GetFileNameWithoutExtension($found) | Should -Be $name
    }

    It 'finds a known tool in its install folder when it is not on PATH' {
        $root = New-DlTestRoot
        try {
            $folder = Join-Path $root '7-Zip'
            New-Item -ItemType Directory -Path $folder | Out-Null
            New-Item -ItemType File -Path (Join-Path $folder '7z.exe') | Out-Null
            Mock -ModuleName DlScripts Get-Command { $null }
            Mock -ModuleName DlScripts Test-DlWindows { $true }
            Mock -ModuleName DlScripts Get-DlKnownToolDirectory { $folder }
            $found = InModuleScope DlScripts { Find-DlNativeTool -Name '7z' }
            $found | Should -Be (Join-Path $folder '7z.exe')
        } finally {
            Remove-DlTestRoot -Root $root
        }
    }

    It 'throws with an install hint when the tool is missing' {
        { InModuleScope DlScripts { Find-DlNativeTool -Name 'no-such-tool-for-dl' } } | Should -Throw "*'no-such-tool-for-dl' was not found. Install*"
    }
}

Describe 'Invoke-DlNativeTool' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'returns the exit code and UTF-8 output of both streams' {
        $script = Join-Path $script:Root 'echo.ps1'
        $code = '[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; [Console]::Out.Write("caf$([char]0xE9)"); [Console]::Error.Write("oops"); exit 3'
        [System.IO.File]::WriteAllText($script, $code)
        $result = InModuleScope DlScripts -Parameters @{ Script = $script } {
            Invoke-DlNativeTool -Path (Get-DlPowerShellPath) -ArgumentList @('-NoProfile', '-File', $Script)
        }
        $result.ExitCode | Should -Be 3
        $result.StdOut | Should -Be "caf$([char]0xE9)"
        $result.StdErr | Should -Be 'oops'
    }

    It 'passes arguments with spaces, quotes, trailing backslashes and empty values intact' {
        $script = Join-Path $script:Root 'args.ps1'
        [System.IO.File]::WriteAllText($script, '[Console]::Out.Write(($args -join "|"))')
        $result = InModuleScope DlScripts -Parameters @{ Script = $script } {
            Invoke-DlNativeTool -Path (Get-DlPowerShellPath) -ArgumentList @('-NoProfile', '-File', $Script, 'a b', 'say "hi"', 'back\', 'x\"y')
        }
        $result.StdOut | Should -Be 'a b|say "hi"|back\|x\"y'
    }
}

Describe 'ConvertTo-DlQuotedArgument' {
    It 'quotes only when needed' -TestCases @(
        @{ Value = 'plain'; Expected = 'plain' }
        @{ Value = 'a b'; Expected = '"a b"' }
        @{ Value = ''; Expected = '""' }
        @{ Value = 'say "x"'; Expected = '"say \"x\""' }
        @{ Value = 'C:\my dir\'; Expected = '"C:\my dir\\"' }
    ) {
        (InModuleScope DlScripts -Parameters @{ Value = $Value } { ConvertTo-DlQuotedArgument -Value $Value }) | Should -Be $Expected
    }
}

Describe 'Start-DlDetachedProcess' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'starts a process that runs on its own and returns a pid' {
        $marker = Join-Path $script:Root 'marker.txt'
        $processId = InModuleScope DlScripts -Parameters @{ Marker = $marker } {
            Start-DlDetachedProcess -FilePath (Get-DlPowerShellPath) -Name 'dltest' -ArgumentList @('-NoProfile', '-Command', "Set-Content -LiteralPath '$Marker' -Value started")
        }
        $processId | Should -BeGreaterThan 0
        $deadline = [datetime]::UtcNow.AddSeconds(30)
        while (-not (Test-Path -LiteralPath $marker) -and [datetime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 200
        }
        Test-Path -LiteralPath $marker | Should -BeTrue
    }

    It 'rejects a name that is not safe in a unit name' {
        { InModuleScope DlScripts { Start-DlDetachedProcess -FilePath 'x' -Name 'bad name;' } } | Should -Throw
    }
}

Describe 'Shell quoting for the Linux starter' {
    It 'wraps in single quotes and escapes embedded ones' {
        (InModuleScope DlScripts { ConvertTo-DlShellQuote -Value "it's here" }) | Should -Be "'it'\''s here'"
    }
}
