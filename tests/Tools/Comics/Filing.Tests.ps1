BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Folder {
        param([string]$Root, [string]$Series, [string]$Query = 'q')
        InModuleScope DlScripts -Parameters @{ Root = $Root; Series = $Series; Query = $Query } { Get-ComicSeriesFolder -Root $Root -Series $Series -Query $Query }
    }
}

Describe 'Get-ComicSeriesFolder' {
    BeforeEach { $script:Root = New-DlTestRoot; InModuleScope DlScripts { Set-DlLogOption -Quiet:$true } }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'makes a Windows-safe folder name under the root' {
        Get-Folder $script:Root 'Batman: Year One?' | Should -Be (Join-Path $script:Root 'Batman - Year One')
    }

    It 'reuses an existing folder spelled differently' {
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'Batman - Hush') | Out-Null
        Get-Folder $script:Root 'batman hush' | Should -Be (Join-Path $script:Root 'Batman - Hush')
    }

    It 'falls back to the query, then to Comics, when the series has nothing usable' {
        Get-Folder $script:Root '???' 'Saga' | Should -Be (Join-Path $script:Root 'Saga')
        Get-Folder $script:Root '' '***' | Should -Be (Join-Path $script:Root 'Comics')
    }
}
