BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    InModuleScope DlScripts {
        function script:Get-TestStderr {
            param([scriptblock]$Action)
            $writer = New-Object System.IO.StringWriter
            $original = [Console]::Error
            [Console]::SetError($writer)
            try { & $Action } finally { [Console]::SetError($original) }
            return $writer.ToString()
        }
    }
}

Describe 'Write-DlLog' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        Mock -ModuleName DlScripts Test-DlStderrInteractive { $false }
        InModuleScope DlScripts { Set-DlLogOption -ShowDebug:$false -Quiet:$false -FilePath '' }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'writes the level and message to stderr only' {
        $text = InModuleScope DlScripts { Get-TestStderr { Write-DlLog -Level WARN -Message 'careful' } }
        $text | Should -Be "[WARN] careful$([Environment]::NewLine)"
    }

    It 'hides DEBUG until ShowDebug is set' {
        $hidden = InModuleScope DlScripts { Get-TestStderr { Write-DlLog -Level DEBUG -Message 'detail' } }
        $shown = InModuleScope DlScripts { Set-DlLogOption -ShowDebug; Get-TestStderr { Write-DlLog -Level DEBUG -Message 'detail' } }
        $hidden | Should -BeNullOrEmpty
        $shown | Should -Match '\[DEBUG\] detail'
    }

    It 'Quiet hides INFO and SUCCESS but keeps WARN and ERROR' {
        $text = InModuleScope DlScripts {
            Set-DlLogOption -Quiet
            Get-TestStderr {
                Write-DlLog -Level INFO -Message 'i'
                Write-DlLog -Level SUCCESS -Message 's'
                Write-DlLog -Level WARN -Message 'w'
                Write-DlLog -Level ERROR -Message 'e'
            }
        }
        $text | Should -Not -Match '\[INFO\]|\[SUCCESS\]'
        $text | Should -Match '\[WARN\] w'
        $text | Should -Match '\[ERROR\] e'
    }

    It 'adds timestamped lines to the file sink, UTF-8 without BOM, appended, DEBUG included' {
        $path = Join-Path $script:Root 'logs/job.log'
        InModuleScope DlScripts -Parameters @{ Path = $path; Clock = $clock } {
            Set-DlLogOption -FilePath $Path
            Get-TestStderr { Write-DlLog -Level DEBUG -Message 'first'; Write-DlLog -Level INFO -Message 'second' } | Out-Null
        }
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Not -Be 0xEF
        $lines = @([System.IO.File]::ReadAllLines($path))
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \[DEBUG\] first$'
        $lines[1] | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \[INFO\] second$'
    }

    It 'colours with ANSI codes in the text on Linux, never with the console colour' {
        Mock -ModuleName DlScripts Test-DlStderrInteractive { $true }
        Mock -ModuleName DlScripts Test-DlWindows { $false }
        $text = InModuleScope DlScripts { Get-TestStderr { Write-DlLog -Level ERROR -Message 'bad' } }
        $esc = [string][char]27
        $text | Should -Match ([regex]::Escape("$esc[31m[ERROR] bad$esc[0m"))
    }

    It 'adds no colour codes when stderr is redirected' {
        $text = InModuleScope DlScripts { Get-TestStderr { Write-DlLog -Level ERROR -Message 'bad' } }
        $text | Should -Not -Match ([string][char]27)
    }
}

Describe 'Write-DlProgress' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -ShowDebug:$false -Quiet:$false -FilePath '' }
        $clock = @{ Now = [datetime]'2026-01-01T00:00:00Z' }
        Mock -ModuleName DlScripts Get-DlUtcNow { $clock.Now }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'overwrites one line on an interactive stderr' {
        Mock -ModuleName DlScripts Test-DlStderrInteractive { $true }
        $text = InModuleScope DlScripts { Get-TestStderr { Write-DlProgress -Text 'Downloading' -Fraction 0.5 } }
        $text | Should -Be "`rDownloading 50%"
    }

    It 'prints nothing on a redirected stderr' {
        Mock -ModuleName DlScripts Test-DlStderrInteractive { $false }
        $text = InModuleScope DlScripts { Get-TestStderr { Write-DlProgress -Text 'Downloading' -Fraction 0.5 } }
        $text | Should -BeNullOrEmpty
    }

    It 'clears the progress line before the next log line' {
        Mock -ModuleName DlScripts Test-DlStderrInteractive { $true }
        Mock -ModuleName DlScripts Test-DlWindows { $false }
        $text = InModuleScope DlScripts {
            Get-TestStderr { Write-DlProgress -Text 'Downloading' -Fraction 0.25; Write-DlLog -Level WARN -Message 'x' }
        }
        $text | Should -Match ([regex]::Escape("`r" + (' ' * 'Downloading 25%'.Length) + "`r"))
    }

    It 'writes to the file sink at most every 30 seconds and not to the console' {
        Mock -ModuleName DlScripts Test-DlStderrInteractive { $true }
        $path = Join-Path $script:Root 'p.log'
        $console = InModuleScope DlScripts -Parameters @{ Path = $path; Clock = $clock } {
            Set-DlLogOption -FilePath $Path
            Get-TestStderr {
                Write-DlProgress -Text 'a' -Fraction 0.1
                $Clock.Now = $Clock.Now.AddSeconds(10)
                Write-DlProgress -Text 'b' -Fraction 0.2
                $Clock.Now = $Clock.Now.AddSeconds(25)
                Write-DlProgress -Text 'c' -Fraction 0.3
            }
        }
        $console | Should -BeNullOrEmpty
        $lines = @([System.IO.File]::ReadAllLines($path))
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match '\[INFO\] a 10%$'
        $lines[1] | Should -Match '\[INFO\] c 30%$'
    }
}
