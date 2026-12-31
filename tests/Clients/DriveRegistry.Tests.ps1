BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Get-DriveRegistryPath' {
    BeforeAll {
        function script:Get-Path {
            param([string]$Media = 'tv', [string]$BaseUrl = 'http://r')
            InModuleScope DlScripts -Parameters @{ Media = $Media; BaseUrl = $BaseUrl } { Get-DriveRegistryPath -BaseUrl $BaseUrl -Media $Media }
        }
    }
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Log = Join-Path $script:Root 'dl.log'
        InModuleScope DlScripts -Parameters @{ Path = $script:Log } { Set-DlLogOption -FilePath $Path }
        $script:Http = Use-DlFakeHttp
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'returns the absolute path of the registry pick' {
        $script:Http.AddRoute('^GET http://127\.0\.0\.1:9600/resolve\?media=anime_series\n', (New-DlFakeResponse -Text '{"pick":{"letter":"G","absPath":"G:\\Media\\TV","freeGB":500}}'))
        Get-Path -BaseUrl 'http://127.0.0.1:9600/' -Media 'anime_series' | Should -Be 'G:\Media\TV'
    }

    It 'returns $null when the registry has no pick for the media' -TestCases @(
        @{ Json = '{"pick":null}' }
        @{ Json = '{"drives":[]}' }
        @{ Json = '{}' }
    ) {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Text $Json))
        Get-Path | Should -BeNullOrEmpty
    }

    It 'returns $null after one short try and logs at DEBUG when the registry is not reachable' -TestCases @(
        @{ Kind = 'Fault'; Why = 'injected network failure' }
        @{ Kind = 'TimeOut'; Why = 'timed out after 3 s' }
    ) {
        $answer = @{ $Kind = $true }
        $script:Http.AddRoute('.', (New-DlFakeResponse @answer))
        Get-Path | Should -BeNullOrEmpty
        @($script:Http.GetRequests()).Count | Should -Be 1
        Get-Content -LiteralPath $script:Log -Raw | Should -BeLike "*``[DEBUG``] Drive registry is not reachable*$Why*"
    }

    It 'throws on an HTTP error status' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Status 500 -Text 'x'))
        { Get-Path } | Should -Throw '*returned 500*'
    }

    It 'escapes the media type in the query' {
        # The route matches the URI as sent; the recorded one is shown unescaped.
        $sent = [regex]::Escape('GET http://r/resolve?media=a%20b%26c') + '\n'
        $script:Http.AddRoute($sent, (New-DlFakeResponse -Text '{}'))
        Get-Path -Media 'a b&c' | Should -BeNullOrEmpty
        @($script:Http.GetRequests()).Count | Should -Be 1
    }
}
