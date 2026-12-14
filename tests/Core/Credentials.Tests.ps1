BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-Secret {
        param([string]$Text)
        ConvertTo-SecureString -String $Text -AsPlainText -Force
    }
}

Describe 'the credential store' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'round-trips the user name and the secret' {
        $secret = New-Secret 'pa55 w0rd&='
        $path = InModuleScope DlScripts -Parameters @{ Secret = $secret } { Set-DlCredential -Name 'appnetica' -UserName 'me@example.test' -Secret $Secret }
        $path | Should -Be (Join-Path (Join-Path $env:DL_CONFIG_HOME 'credentials') 'appnetica.json')
        $credential = InModuleScope DlScripts { Get-DlCredential -Name 'appnetica' }
        $credential.Name | Should -Be 'appnetica'
        $credential.UserName | Should -Be 'me@example.test'
        $credential.Secret | Should -BeOfType [securestring]
        InModuleScope DlScripts -Parameters @{ S = $credential.Secret } { ConvertFrom-DlSecret -Secret $S } | Should -Be 'pa55 w0rd&='
    }

    It 'does not keep the secret in plain text on Windows' -Skip:(-not ($env:OS -eq 'Windows_NT')) {
        $secret = New-Secret 'topsecretvalue'
        $path = InModuleScope DlScripts -Parameters @{ Secret = $secret } { Set-DlCredential -Name 'x' -UserName 'u' -Secret $Secret }
        [System.IO.File]::ReadAllText($path) | Should -Not -BeLike '*topsecretvalue*'
    }

    It 'on Linux stores the secret as is and makes the file owner-only before writing it' {
        Mock -ModuleName DlScripts Test-DlWindows { $false }
        Mock -ModuleName DlScripts Set-DlOwnerOnlyFile { $script:Locked = (Get-Item -LiteralPath $Path).Length }
        $script:Locked = $null
        $secret = New-Secret 'plainvalue'
        $path = InModuleScope DlScripts -Parameters @{ Secret = $secret } { Set-DlCredential -Name 'x' -UserName 'u' -Secret $Secret }
        $script:Locked | Should -Be 0
        (InModuleScope DlScripts { Get-DlCredential -Name 'x' }).UserName | Should -Be 'u'
        InModuleScope DlScripts { ConvertFrom-DlSecret -Secret (Get-DlCredential -Name 'x').Secret } | Should -Be 'plainvalue'
    }

    It 'throws naming the command to run when the credential is missing' {
        { InModuleScope DlScripts { Get-DlCredential -Name 'nothing' } } | Should -Throw '*dl credential set nothing*'
    }

    It 'rejects names with anything but letters, digits and dashes' -ForEach @('bad name', '../x', 'a.b', '', 'a_b') {
        { InModuleScope DlScripts -Parameters @{ N = $_ } { Get-DlCredential -Name $N } } | Should -Throw
    }

    It 'lists names and user names without secrets, sorted, and removes one' {
        InModuleScope DlScripts -Parameters @{ A = (New-Secret 'one'); B = (New-Secret 'two') } {
            Set-DlCredential -Name 'zeta' -UserName 'zed' -Secret $A | Out-Null
            Set-DlCredential -Name 'alpha' -UserName 'ann' -Secret $B | Out-Null
        }
        $rows = @(InModuleScope DlScripts { Get-DlCredentialName })
        $rows.Name | Should -Be @('alpha', 'zeta')
        $rows.UserName | Should -Be @('ann', 'zed')
        ($rows | ConvertTo-Json) | Should -Not -BeLike '*one*'
        InModuleScope DlScripts { Remove-DlCredential -Name 'zeta' } | Should -BeTrue
        InModuleScope DlScripts { Remove-DlCredential -Name 'zeta' } | Should -BeFalse
        @(InModuleScope DlScripts { Get-DlCredentialName }).Count | Should -Be 1
    }

    It 'lists nothing when no credential was ever stored' {
        @(InModuleScope DlScripts { Get-DlCredentialName }).Count | Should -Be 0
    }
}
