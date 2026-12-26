BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $commands = Join-Path $PSScriptRoot 'CliTestCommands.ps1'
    InModuleScope DlScripts -Parameters @{ Commands = $commands } { . $Commands }
}

Describe 'Help' {
    BeforeEach { Mock -ModuleName DlScripts Test-DlStderrInteractive { $false } }

    It 'lists the commands with their summaries and hides hidden ones' {
        $text = (Invoke-DlCliCaptured -Arguments @('help')).StdOut
        $text | Should -Match 'dl <link>'
        $text | Should -Match 'Usage: dl <command> \[options\]'
        $text | Should -Match 'clitest\s+A fake command'
        $text | Should -Match 'jobs\s+List every background job'
        $text | Should -Not -Match 'clitest-hidden'
        $text | Should -Not -Match '\bworker\b'
        $text | Should -Match 'pause\s+Pause a download'
        $text | Should -Match 'resume\s+Continue a paused'
        $text | Should -Match 'remove\s+Remove a download'
    }

    It 'shows the same list with no arguments and with --help' {
        $plain = Invoke-DlCliCaptured -Arguments @()
        $flagged = Invoke-DlCliCaptured -Arguments @('--help')
        $plain.ExitCode | Should -Be 0
        $plain.StdOut | Should -Be (Invoke-DlCliCaptured -Arguments @('help')).StdOut
        $flagged.StdOut | Should -Be $plain.StdOut
    }

    It 'builds a command page from its signature and comment-based help' {
        $help = Invoke-DlCliCaptured -Arguments @('help', 'clitest')
        $help.ExitCode | Should -Be 0
        $help.StdOut | Should -Match 'Usage: dl clitest <query\.\.\.> \[options\]'
        $help.StdOut | Should -Match 'Fake command for the CLI tests\.'
        $help.StdOut | Should -Match 'Echoes its parameters back as a saved result\.'
        $help.StdOut | Should -Match '--dest <string>\s+Where to save\.'
        $help.StdOut | Should -Match '--quality <string>\s+How good\. Values: low\|high'
        $help.StdOut | Should -Match '--dry-run\s*\r?\n'
        $help.StdOut | Should -Match '--count <int32>'
        $help.StdOut | Should -Match '--json\s+Print the result as one JSON document\.'
    }

    It 'shows the same page for <command> --help and does not run the command' {
        $viaHelp = Invoke-DlCliCaptured -Arguments @('help', 'clitest')
        $viaFlag = Invoke-DlCliCaptured -Arguments @('clitest', 'some query', '--help')
        $viaFlag.StdOut | Should -Be $viaHelp.StdOut
        $viaFlag.StdErr | Should -BeNullOrEmpty
    }

    It 'shows help even when a required argument is missing' {
        $result = Invoke-DlCliCaptured -Arguments @('clitest-id', '--help')
        $result.ExitCode | Should -Be 0
        $result.StdOut | Should -Match 'Usage: dl clitest-id <id> \[options\]'
    }

    It 'treats a help request for an unknown command as a usage error' {
        $result = Invoke-DlCliCaptured -Arguments @('help', 'nosuchcmd')
        $result.ExitCode | Should -Be 3
        $result.StdErr | Should -Match "Unknown command 'nosuchcmd'"
    }

    It 'falls back to the registry summary for a command without help text' {
        InModuleScope DlScripts {
            function script:Invoke-CliTestBare { [CmdletBinding()] param() }
            Register-DlCommand -Name 'clitest-bare' -Function 'Invoke-CliTestBare' -Summary 'Summary from the registry'
        }
        (Invoke-DlCliCaptured -Arguments @('help', 'clitest-bare')).StdOut | Should -Match 'Summary from the registry'
    }
}
