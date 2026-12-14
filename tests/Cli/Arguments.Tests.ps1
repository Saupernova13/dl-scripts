BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $commands = Join-Path $PSScriptRoot 'CliTestCommands.ps1'
    InModuleScope DlScripts -Parameters @{ Commands = $commands } { . $Commands }
}

Describe 'ConvertFrom-DlArgument' {
    BeforeAll {
        function script:Parse {
            param([string]$Command = 'clitest', [string[]]$Arguments = @())
            InModuleScope DlScripts -Parameters @{ Command = $Command; Arguments = $Arguments } {
                ConvertFrom-DlArgument -CommandName $Command -Arguments $Arguments
            }
        }
        function script:Fail {
            param([string]$Command = 'clitest', [string[]]$Arguments = @())
            InModuleScope DlScripts -Parameters @{ Command = $Command; Arguments = $Arguments } {
                try { ConvertFrom-DlArgument -CommandName $Command -Arguments $Arguments | Out-Null; $null } catch { $_.Exception }
            }
        }
    }

    It 'joins unquoted words into the remaining-arguments parameter' {
        (Parse -Arguments 'my', 'show', 'name').Parameters.Query | Should -Be 'my show name'
        (Parse -Arguments 'one title').Parameters.Query | Should -Be 'one title'
    }

    It 'accepts words on both sides of a flag' {
        $parsed = Parse -Arguments 'my', '--dry-run', 'show'
        $parsed.Parameters.Query | Should -Be 'my show'
        $parsed.Parameters.DryRun | Should -BeTrue
    }

    It 'maps a switch to a bare flag and PascalCase to kebab-case' {
        $parsed = Parse -Arguments '--dry-run'
        $parsed.Parameters.ContainsKey('DryRun') | Should -BeTrue
        $parsed.Parameters.ContainsKey('Query') | Should -BeFalse
    }

    It 'takes a value as the next word or after =, keeping spaces and backslashes' {
        (Parse -Arguments '--dest', 'D:\My TV').Parameters.Dest | Should -Be 'D:\My TV'
        (Parse -Arguments '--dest=D:\My TV\x=y').Parameters.Dest | Should -Be 'D:\My TV\x=y'
    }

    It 'converts to the parameter type' {
        (Parse -Arguments '--count', '5').Parameters.Count | Should -BeOfType ([int])
        (Parse -Arguments '--count=-5').Parameters.Count | Should -Be -5
        (Parse -Arguments '--count', '-5').Parameters.Count | Should -Be -5
    }

    It 'rejects a value of the wrong type, naming the flag' -TestCases @(
        @{ Value = 'abc' }, @{ Value = '1.5' }, @{ Value = '' }
    ) {
        $failure = Fail -Arguments "--count=$Value"
        $failure.Message | Should -Match "Invalid value '$([regex]::Escape($Value))' for --count"
        InModuleScope DlScripts -Parameters @{ Failure = $failure } { Test-DlUsageError -Exception $Failure } | Should -BeTrue
    }

    It 'checks ValidateSet case-insensitively and lists the choices' {
        (Parse -Arguments '--quality', 'HIGH').Parameters.Quality | Should -Be 'high'
        (Fail -Arguments '--quality', 'medium').Message | Should -Be "Invalid value 'medium' for --quality. Choose one of: low, high."
    }

    It 'collects a string array from repeats and commas' {
        $tags = (Parse -Arguments '--tag', 'a,b', '--tag', 'c').Parameters.Tag
        $tags | Should -Be @('a', 'b', 'c')
        , $tags | Should -BeOfType ([string[]])
    }

    It 'accepts an [Alias()] as a flag' {
        (Parse -Arguments '--srv', 'x').Parameters.Server | Should -Be 'x'
        (Parse -Arguments '--server', 'y').Parameters.Server | Should -Be 'y'
    }

    It 'suggests the closest flag for an unknown one' {
        (Fail -Arguments '--dst', 'x').Message | Should -Be "Unknown option '--dst'. Did you mean '--dest'?"
        (Fail -Arguments '--jsno').Message | Should -Match "Did you mean '--json'\?"
        (Fail -Arguments '--zzzzzzzz').Message | Should -Be "Unknown option '--zzzzzzzz'."
    }

    It 'does not offer PowerShell common parameters as flags' {
        (Fail -Arguments '--error-action', 'stop').Message | Should -BeLike "Unknown option '--error-action'*"
    }

    It 'rejects a value flag without a value' {
        (Fail -Arguments '--dest').Message | Should -Be "Option '--dest' needs a value."
        (Fail -Arguments '--dest', '--dry-run').Message | Should -Be "Option '--dest' needs a value."
    }

    It 'rejects a value on a switch or a global flag' {
        (Fail -Arguments '--dry-run=true').Message | Should -Be "Option '--dry-run' does not take a value."
        (Fail -Arguments '--json=1').Message | Should -Be "Option '--json' does not take a value."
    }

    It 'treats everything after -- as words' {
        (Parse -Arguments '--', '--not-a-flag', '-x').Parameters.Query | Should -Be '--not-a-flag -x'
    }

    It 'rejects an unknown single-dash option but accepts a lone dash and a number as words' {
        (Fail -Arguments '-x').Message | Should -BeLike "Unknown option*"
        (Parse -Arguments '-', '5').Parameters.Query | Should -Be '- 5'
    }

    It 'reads the global flags' {
        $parsed = Parse -Arguments '--json', '--verbose', '--quiet'
        $parsed.Json | Should -BeTrue
        $parsed.Verbose | Should -BeTrue
        $parsed.Quiet | Should -BeTrue
        $parsed.Help | Should -BeFalse
        $parsed.Parameters.Count | Should -Be 0
    }

    It 'reads --help, -h and -? as help' -TestCases @(@{ Flag = '--help' }, @{ Flag = '-h' }, @{ Flag = '-?' }) {
        (Parse -Arguments $Flag).Help | Should -BeTrue
    }

    It 'rejects an extra positional when no parameter takes the remaining words' {
        (Fail -Command 'clitest-id' -Arguments 'one', 'two').Message | Should -Be "Unexpected argument 'two'."
    }

    It 'requires a mandatory parameter, but not when help is asked for' {
        (Fail -Command 'clitest-id').Message | Should -Be 'Missing required argument <id>.'
        (Parse -Command 'clitest-id' -Arguments '--help').Help | Should -BeTrue
        (Parse -Command 'clitest-id' -Arguments 'abc').Parameters.Id | Should -Be 'abc'
    }

    It 'throws a usage error for an unknown command' {
        $failure = Fail -Command 'clitset'
        $failure.Message | Should -Match "Did you mean 'clitest'\?"
    }
}
