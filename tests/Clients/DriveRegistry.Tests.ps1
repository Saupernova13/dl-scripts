BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Get-DriveRegistryPath' {
    BeforeEach { Mock -ModuleName DlScripts Write-DlLog { } }

    It 'returns the absolute path of the registry pick' {
        $captured = @{}
        Mock -ModuleName DlScripts Invoke-DlHttp {
            $captured.Uri = $Uri
            $captured.TimeoutSec = $TimeoutSec
            $captured.MaxAttempts = $MaxAttempts
            '{"pick":{"letter":"G","absPath":"G:\\Media\\TV","freeGB":500}}' | ConvertFrom-Json
        }
        $path = InModuleScope DlScripts { Get-DriveRegistryPath -BaseUrl 'http://127.0.0.1:9600/' -Media 'anime_series' }
        $path | Should -Be 'G:\Media\TV'
        $captured.Uri | Should -Be 'http://127.0.0.1:9600/resolve?media=anime_series'
        $captured.TimeoutSec | Should -Be 3
        $captured.MaxAttempts | Should -Be 1
    }

    It 'returns $null when the registry has no pick for the media' -TestCases @(
        @{ Json = '{"pick":null}' }
        @{ Json = '{"drives":[]}' }
        @{ Json = '{}' }
    ) {
        Mock -ModuleName DlScripts Invoke-DlHttp { $Json | ConvertFrom-Json }
        (InModuleScope DlScripts { Get-DriveRegistryPath -BaseUrl 'http://r' -Media 'tv' }) | Should -BeNullOrEmpty
    }

    It 'returns $null and logs at DEBUG when the registry is not reachable' -TestCases @(
        @{ Kind = 'refused' }
        @{ Kind = 'timeout' }
    ) {
        $failure = if ($Kind -eq 'refused') { New-Object System.Net.Http.HttpRequestException('connection refused') } else { New-Object System.TimeoutException('timed out') }
        Mock -ModuleName DlScripts Invoke-DlHttp { throw $failure }
        (InModuleScope DlScripts { Get-DriveRegistryPath -BaseUrl 'http://r' -Media 'tv' }) | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'DEBUG' -and $Message -like '*not reachable*' } -Times 1 -Exactly
    }

    It 'throws on an HTTP error status' {
        $failure = New-Object System.Net.Http.HttpRequestException('GET http://r/resolve returned 500 Internal Server Error')
        $failure.Data['StatusCode'] = 500
        Mock -ModuleName DlScripts Invoke-DlHttp { throw $failure }
        { InModuleScope DlScripts { Get-DriveRegistryPath -BaseUrl 'http://r' -Media 'tv' } } | Should -Throw '*returned 500*'
    }

    It 'escapes the media type in the query' {
        $captured = @{}
        Mock -ModuleName DlScripts Invoke-DlHttp { $captured.Uri = $Uri; '{}' | ConvertFrom-Json }
        InModuleScope DlScripts { Get-DriveRegistryPath -BaseUrl 'http://r' -Media 'a b&c' } | Out-Null
        $captured.Uri | Should -Be 'http://r/resolve?media=a%20b%26c'
    }
}
