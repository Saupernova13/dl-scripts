BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Results' {
    It 'builds a typed result with the data keys beside the core fields' {
        $result = InModuleScope DlScripts {
            New-DlResult -Tool 'tv' -Status saved -Title 'Show' -Message 'done' -Data @{ paths = @('a', 'b') }
        }
        $result.PSObject.TypeNames[0] | Should -Be 'DlScripts.Result'
        $result.tool | Should -Be 'tv'
        $result.status | Should -Be 'saved'
        $result.title | Should -Be 'Show'
        $result.message | Should -Be 'done'
        $result.paths | Should -Be @('a', 'b')
    }

    It 'rejects a status outside the vocabulary' {
        { InModuleScope DlScripts { New-DlResult -Tool 't' -Status 'weird' -Title 'x' } } | Should -Throw
    }

    It 'refuses data that would replace a core field' {
        { InModuleScope DlScripts { New-DlResult -Tool 't' -Status saved -Title 'x' -Data @{ status = 'failed' } } } | Should -Throw "*may not replace*"
    }

    It 'maps every status to its exit code' -TestCases @(
        @{ Status = 'saved'; Code = 0 }, @{ Status = 'queued'; Code = 0 }, @{ Status = 'started'; Code = 0 },
        @{ Status = 'listed'; Code = 0 }, @{ Status = 'upToDate'; Code = 0 },
        @{ Status = 'paused'; Code = 0 }, @{ Status = 'removed'; Code = 0 },
        @{ Status = 'notFound'; Code = 2 }, @{ Status = 'failed'; Code = 1 }
    ) {
        $code = InModuleScope DlScripts -Parameters @{ Status = $Status } {
            Get-DlExitCode -Result (New-DlResult -Tool 't' -Status $Status -Title 'x')
        }
        $code | Should -Be $Code
    }
}
