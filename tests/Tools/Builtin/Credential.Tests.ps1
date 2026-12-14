BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Invoke-DlCredential' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Read-Host { if ($AsSecureString) { ConvertTo-SecureString -String 'sekrit' -AsPlainText -Force } else { 'someone' } }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is registered and documents its parameters' {
        (InModuleScope DlScripts { Get-DlCommand -Name 'credential' }).Function | Should -Be 'Invoke-DlCredential'
        $help = InModuleScope DlScripts { Get-Help Invoke-DlCredential -Full }
        foreach ($name in 'Action', 'Name') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
    }

    It 'set prompts, stores and reports saved without echoing the secret' {
        $result = InModuleScope DlScripts { Invoke-DlCredential -Action set -Name 'appnetica' }
        $result.status | Should -Be 'saved'
        $result.title | Should -Be 'appnetica'
        ($result | ConvertTo-Json -Depth 5) | Should -Not -BeLike '*sekrit*'
        (InModuleScope DlScripts { Get-DlCredential -Name 'appnetica' }).UserName | Should -Be 'someone'
    }

    It 'list shows names and user names only' {
        InModuleScope DlScripts { Invoke-DlCredential -Action set -Name 'appnetica' | Out-Null }
        $result = InModuleScope DlScripts { Invoke-DlCredential -Action list }
        $result.status | Should -Be 'listed'
        @($result.items).Count | Should -Be 1
        $result.items[0].label | Should -Be 'appnetica (someone)'
        ($result | ConvertTo-Json -Depth 5) | Should -Not -BeLike '*sekrit*'
    }

    It 'remove deletes one and reports notFound for an unknown name' {
        InModuleScope DlScripts { Invoke-DlCredential -Action set -Name 'appnetica' | Out-Null }
        (InModuleScope DlScripts { Invoke-DlCredential -Action remove -Name 'appnetica' }).status | Should -Be 'saved'
        (InModuleScope DlScripts { Invoke-DlCredential -Action remove -Name 'appnetica' }).status | Should -Be 'notFound'
    }

    It 'asks for the name and rejects a bad one as a usage error' {
        { InModuleScope DlScripts { Invoke-DlCredential -Action set } } | Should -Throw '*Missing the credential name*'
        { InModuleScope DlScripts { Invoke-DlCredential -Action set -Name 'a b' } } | Should -Throw '*Invalid credential name*'
    }
}
