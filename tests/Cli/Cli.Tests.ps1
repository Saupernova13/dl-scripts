BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $commands = Join-Path $PSScriptRoot 'CliTestCommands.ps1'
    InModuleScope DlScripts -Parameters @{ Commands = $commands } { . $Commands }
}

Describe 'Invoke-DlCli' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        Mock -ModuleName DlScripts Test-DlStderrInteractive { $false }
        InModuleScope DlScripts { Clear-DlConfigCache }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'only exports Invoke-DlCli' {
        @((Get-Module DlScripts).ExportedFunctions.Keys) | Should -Be @('Invoke-DlCli')
    }

    It 'leaves no loader leftovers in module scope' {
        $left = InModuleScope DlScripts {
            @(Get-Variable -Name dlProtocols, dlLoadOrder, dlFile -ErrorAction SilentlyContinue) + @(Get-Command -Name Get-DlSourceFile -ErrorAction SilentlyContinue)
        }
        $left | Should -BeNullOrEmpty
    }
    It 'runs the command with its parsed parameters and prints the summary on stdout' {
        $run = Invoke-DlCliCaptured -Arguments @('clitest', 'my', 'show', '--dest', 'D:\TV', '--count', '3', '--dry-run')
        $run.ExitCode | Should -Be 0
        $run.StdOut | Should -Be "Saved: my show$([Environment]::NewLine)  D:\TV/one$([Environment]::NewLine)  D:\TV/two$([Environment]::NewLine)"
        $run.StdErr | Should -Match '\[INFO\] chatter'
        $run.StdErr | Should -Not -Match 'detail'
    }

    It 'prints one JSON document with --json and keeps logs off stdout' {
        $run = Invoke-DlCliCaptured -Arguments @('clitest', 'q', '--count', '3', '--dry-run', '--json')
        $parsed = $run.StdOut | ConvertFrom-Json
        $parsed.status | Should -Be 'saved'
        $parsed.title | Should -Be 'q'
        $parsed.count | Should -Be 3
        $parsed.dryRun | Should -BeTrue
        $run.StdOut | Should -Not -Match 'chatter'
        $run.StdOut | Should -Match '^[\x00-\x7F\r\n]*$'
    }

    It '--quiet hides INFO lines and --verbose shows DEBUG lines' {
        (Invoke-DlCliCaptured -Arguments @('clitest', 'q', '--quiet')).StdErr | Should -Not -Match 'chatter'
        (Invoke-DlCliCaptured -Arguments @('clitest', 'q', '--verbose')).StdErr | Should -Match '\[DEBUG\] detail'
        (Invoke-DlCliCaptured -Arguments @('clitest', 'q')).StdErr | Should -Not -Match 'detail'
    }

    It 'finds the result among stray pipeline output' {
        $run = Invoke-DlCliCaptured -Arguments @('clitest-noisy')
        $run.ExitCode | Should -Be 0
        $run.StdOut | Should -Match 'Up to date: Nothing new'
    }

    It 'exits 2 for a notFound result' {
        $run = Invoke-DlCliCaptured -Arguments @('clitest-id', 'xyz')
        $run.ExitCode | Should -Be 2
        $run.StdOut | Should -Match "Not found: xyz"
    }

    It 'turns a thrown exception into a failed result with exit 1 and the stack at DEBUG' {
        $run = Invoke-DlCliCaptured -Arguments @('clitest-throw', '--verbose')
        $run.ExitCode | Should -Be 1
        $run.StdOut | Should -Match 'Failed: clitest-throw'
        $run.StdOut | Should -Match 'it broke'
        $run.StdErr | Should -Match '\[DEBUG\] .*Invoke-CliTestThrow'
        $json = (Invoke-DlCliCaptured -Arguments @('clitest-throw', '--json')).StdOut | ConvertFrom-Json
        $json.status | Should -Be 'failed'
        $json.error | Should -Be 'it broke'
    }

    It 'fails a command that returns no result' {
        $run = Invoke-DlCliCaptured -Arguments @('clitest-nothing')
        $run.ExitCode | Should -Be 1
        $run.StdOut | Should -Match "returned no result"
    }

    It 'exits 3 with usage on stderr and nothing on stdout for bad arguments' -TestCases @(
        @{ Arguments = @('clitest', '--dst', 'x'); Message = "Unknown option '--dst'. Did you mean '--dest'?" }
        @{ Arguments = @('clitest', '--quality', 'medium'); Message = 'Choose one of: low, high' }
        @{ Arguments = @('clitest-id'); Message = 'Missing required argument <id>.' }
        @{ Arguments = @('clitset'); Message = "Unknown command 'clitset'. Did you mean 'clitest'?" }
        @{ Arguments = @('clitest-usage'); Message = 'those flags cannot be combined' }
    ) {
        $run = Invoke-DlCliCaptured -Arguments $Arguments
        $run.ExitCode | Should -Be 3
        $run.StdOut | Should -BeNullOrEmpty
        $run.StdErr | Should -BeLike "*$Message*"
        $run.StdErr | Should -Match 'Usage: dl'
    }

    It 'prints the usage of the command that was mistyped' {
        (Invoke-DlCliCaptured -Arguments @('clitest', '--dst')).StdErr | Should -Match 'Usage: dl clitest <query\.\.\.>'
    }

    It 'runs link for a link as the first word, with the whole link and the later flags' {
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' } }
        $http = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $http
        $http.AddRoute(' https://x\.test/', (New-DlFakeResponse -ContentType 'application/x-bittorrent'))
        $out = Join-Path $script:Root 'out'
        try {
            $run = Invoke-DlCliCaptured -Arguments @('HTTPS://x.test/dl?id=1&name=a%20b', '--dest', $out, '--json')
            $spelled = (Invoke-DlCliCaptured -Arguments @('link', 'magnet:?xt=urn:btih:A&dn=B', '--json')).StdOut | ConvertFrom-Json
        } finally {
            Reset-DlFakeHttp
        }
        $run.ExitCode | Should -Be 0
        $json = $run.StdOut | ConvertFrom-Json
        $json.tool | Should -Be 'link'
        $json.status | Should -Be 'queued'
        $json.destination | Should -Be $out
        $sent = [uri]::UnescapeDataString((Get-DlFakeQBittorrentChange -Handler $http)[0]) -replace '^add ' -split '&(?=savepath=|urls=)'
        $sent | Should -Contain 'urls=HTTPS://x.test/dl?id=1&name=a%20b'
        $sent | Should -Contain "savepath=$out"
        $spelled.title | Should -Be 'B'
    }

    It 'runs jobs and status end to end against the real store' {
        $empty = Invoke-DlCliCaptured -Arguments @('jobs')
        $empty.ExitCode | Should -Be 0
        $empty.StdOut | Should -Match 'No jobs\.'
        $id = InModuleScope DlScripts { (New-DlJob -Tool 'clitest' -Title 'Saga' -Destination 'd' -Unit items -Total 2).id }
        (Invoke-DlCliCaptured -Arguments @('jobs')).StdOut | Should -Match "$id  clitest  pending  0/2  Saga"
        (Invoke-DlCliCaptured -Arguments @('status', $id)).StdOut | Should -Match "$id  clitest  pending  0/2  Saga"
        $missing = Invoke-DlCliCaptured -Arguments @('status', '000000000000', '--json')
        $missing.ExitCode | Should -Be 2
        ($missing.StdOut | ConvertFrom-Json).status | Should -Be 'notFound'
    }
}
