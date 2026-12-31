BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest -RealProcess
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

Describe 'Stop-DlProcessTree' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Sleepers = @()
        $script:Sleep = {
            param($Marker)
            $script = Join-Path $script:Root "sleep-$Marker.ps1"
            [System.IO.File]::WriteAllText($script, 'Start-Sleep -Seconds 120')
            $info = New-Object System.Diagnostics.ProcessStartInfo
            $info.FileName = InModuleScope DlScripts { Get-DlPowerShellPath }
            $info.Arguments = "-NoProfile -File `"$script`" $Marker"
            $info.UseShellExecute = $false
            $info.CreateNoWindow = $true
            $process = [System.Diagnostics.Process]::Start($info)
            $script:Sleepers += $process
            return $process
        }
    }
    AfterEach {
        foreach ($process in $script:Sleepers) {
            if (-not $process.HasExited) { $process.Kill() }
            $process.Dispose()
        }
        Remove-DlTestRoot -Root $script:Root
    }

    It 'stops a real process whose command line holds the text, and waits until it is gone' {
        $process = & $script:Sleep 'dlstopmarker1'
        Start-Sleep -Milliseconds 500
        InModuleScope DlScripts -Parameters @{ Id = $process.Id } { Stop-DlProcessTree -ProcessId $Id -CommandText 'dlstopmarker1' }
        $process.WaitForExit(2000) | Should -BeTrue
    }

    It 'stops nothing when the command line does not hold the text' {
        $process = & $script:Sleep 'dlstopmarker2'
        Start-Sleep -Milliseconds 500
        { InModuleScope DlScripts -Parameters @{ Id = $process.Id } { Stop-DlProcessTree -ProcessId $Id -CommandText 'some-other-job' } } |
            Should -Throw '*not the worker*'
        $process.HasExited | Should -BeFalse
    }

    It 'never stops its own process, even when the text matches' {
        { InModuleScope DlScripts { Stop-DlProcessTree -ProcessId $PID -CommandText 'powershell' } } | Should -Throw '*this process*'
    }

    It 'treats a process that is already gone as success' {
        Mock -ModuleName DlScripts Test-DlProcessAlive { $false }
        Mock -ModuleName DlScripts Get-DlProcessCommandLine { throw 'must not be read' }
        { InModuleScope DlScripts { Stop-DlProcessTree -ProcessId 999999 -CommandText 'x' } } | Should -Not -Throw
    }

    It 'treats a process that exits before its command line is read as success' {
        $script:Reads = 0
        Mock -ModuleName DlScripts Test-DlProcessAlive { $script:Reads++; $script:Reads -eq 1 }
        Mock -ModuleName DlScripts Get-DlProcessCommandLine { '' }
        { InModuleScope DlScripts { Stop-DlProcessTree -ProcessId 999999 -CommandText 'x' } } | Should -Not -Throw
    }

    It 'refuses a live process whose command line cannot be read' {
        Mock -ModuleName DlScripts Test-DlProcessAlive { $true }
        Mock -ModuleName DlScripts Get-DlProcessCommandLine { '' }
        { InModuleScope DlScripts { Stop-DlProcessTree -ProcessId 999999 -CommandText 'x' } } | Should -Throw '*not the worker*'
    }

    It 'throws when the process is still there after the wait' {
        Mock -ModuleName DlScripts Test-DlProcessAlive { $true }
        Mock -ModuleName DlScripts Get-DlProcessCommandLine { 'powershell -File dl.ps1 worker abc123' }
        Mock -ModuleName DlScripts Invoke-DlNativeTool { }
        Mock -ModuleName DlScripts Get-Process { [pscustomobject]@{} | Add-Member -MemberType ScriptMethod -Name Kill -Value { param($tree) } -PassThru }
        { InModuleScope DlScripts { Stop-DlProcessTree -ProcessId 999999 -CommandText 'abc123' } } | Should -Throw '*still running*'
    }
}

Describe 'Test-DlPathInside' {
    It 'is true only for a path strictly inside the folder' {
        $root = Join-Path ([System.IO.Path]::GetTempPath()) 'save'
        $check = { param($Path, $Folder) InModuleScope DlScripts -Parameters @{ Path = $Path; Folder = $Folder } { Test-DlPathInside -Path $Path -Root $Folder } }
        & $check (Join-Path (Join-Path $root 'torrent') 'file.bin') $root | Should -BeTrue
        & $check (Join-Path $root 'file.bin') ($root + [System.IO.Path]::DirectorySeparatorChar) | Should -BeTrue
        & $check $root $root | Should -BeFalse
        & $check (Join-Path $root '..\other\file.bin') $root | Should -BeFalse
        & $check "${root}d$([System.IO.Path]::DirectorySeparatorChar)file.bin" $root | Should -BeFalse
    }
}
