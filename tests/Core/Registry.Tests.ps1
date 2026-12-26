BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Registry' {
    It 'registers a command and finds it by name' {
        $command = InModuleScope DlScripts {
            Register-DlCommand -Name 'regtest' -Function 'Invoke-RegTest' -Summary 'A test' -Worker 'Invoke-RegTestJob' -Control 'Invoke-RegTestControl'
            Get-DlCommand -Name 'regtest'
        }
        $command.Function | Should -Be 'Invoke-RegTest'
        $command.Worker | Should -Be 'Invoke-RegTestJob'
        $command.Control | Should -Be 'Invoke-RegTestControl'
        $command.Summary | Should -Be 'A test'
        $command.Hidden | Should -BeFalse
    }

    It 'refuses a duplicate command name' {
        InModuleScope DlScripts {
            Register-DlCommand -Name 'dupe' -Function 'F' -Summary 's'
            { Register-DlCommand -Name 'dupe' -Function 'F' -Summary 's' } | Should -Throw "*already registered*"
        }
    }

    It 'throws a usage error suggesting the closest name for an unknown command' {
        InModuleScope DlScripts {
            Register-DlCommand -Name 'zoomtest' -Function 'F' -Summary 's'
            $failure = try { Get-DlCommand -Name 'zoomtset'; $null } catch { $_.Exception }
            $failure | Should -Not -BeNullOrEmpty
            Test-DlUsageError -Exception $failure | Should -BeTrue
            $failure.Message | Should -Match "Unknown command 'zoomtset'. Did you mean 'zoomtest'\?"
        }
    }

    It 'gives no suggestion when nothing is close' {
        InModuleScope DlScripts {
            $failure = try { Get-DlCommand -Name 'zzzzzzzz'; $null } catch { $_.Exception }
            $failure.Message | Should -Be "Unknown command 'zzzzzzzz'."
        }
    }

    It 'lists commands sorted by name with hidden ones flagged' {
        InModuleScope DlScripts {
            Register-DlCommand -Name 'zlist' -Function 'F' -Summary 's' -Hidden
            Register-DlCommand -Name 'alist' -Function 'F' -Summary 's'
            $names = @(Get-DlCommandList | ForEach-Object { $_.Name })
            $names.IndexOf('alist') | Should -BeLessThan $names.IndexOf('zlist')
            (Get-DlCommand -Name 'zlist').Hidden | Should -BeTrue
        }
    }

    It 'registers config defaults and rejects a duplicate section' {
        InModuleScope DlScripts {
            Register-DlConfigDefaults -Section 'regsection' -Values @{ b = 2; a = 1 }
            (Get-DlDefaultConfig)['regsection'].Keys | Should -Be @('a', 'b')
            { Register-DlConfigDefaults -Section 'regsection' -Values @{ a = 1 } } | Should -Throw "*already registered*"
        }
    }

    It 'tells a usage error from any other exception' {
        InModuleScope DlScripts {
            Test-DlUsageError -Exception (New-DlUsageError -Message 'bad') | Should -BeTrue
            Test-DlUsageError -Exception (New-Object System.ArgumentException('bad')) | Should -BeFalse
        }
    }
}
