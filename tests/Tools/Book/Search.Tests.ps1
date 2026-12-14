BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $script:Pages = @{}
    foreach ($name in 'gods-and-generals', 'calculus', 'empty') {
        $html = Get-DlFixture -Area libgen -Name "search-$name.html" -Raw
        $rows = InModuleScope DlScripts -Parameters @{ Html = $html } { ConvertFrom-LibGenSearchHtml -Html $Html }
        $script:Pages[$name] = @($rows | ForEach-Object { $_ })
    }
    function script:Find-Rows {
        param([string]$Query, [int]$Pages = 4)
        InModuleScope DlScripts -Parameters @{ Query = $Query; Pages = $Pages } {
            Find-BookRow -Mirrors @('https://a.test', 'https://b.test') -Query $Query -Language 'English' -Pages $Pages
        }
    }
}

Describe 'Find-BookRow' {
    BeforeEach { Mock -ModuleName DlScripts Write-DlLog { } }

    It 'reads later pages from the mirror that answered, drops repeated md5s and stops at an empty page' {
        $asked = @{ Calls = @() }
        Mock -ModuleName DlScripts Search-LibGen {
            $asked.Calls += "$($Mirrors -join ',')#$Page"
            $name = switch ($Page) { 1 { 'gods-and-generals' } 2 { 'calculus' } default { 'empty' } }
            [pscustomobject]@{ Mirror = $Mirrors[-1]; Books = $script:Pages[$name] + $(if ($Page -eq 2) { $script:Pages['gods-and-generals'][0] }) }
        }
        $result = Find-Rows 'x'
        $result.Mirror | Should -Be 'https://b.test'
        @($result.Books).Count | Should -Be ($script:Pages['gods-and-generals'].Count + $script:Pages['calculus'].Count)
        $asked.Calls | Should -Be @('https://a.test,https://b.test#1', 'https://b.test#2', 'https://b.test#3')
    }

    It 'stops after page 1 when it already holds an exact title match' {
        Mock -ModuleName DlScripts Search-LibGen { [pscustomobject]@{ Mirror = 'https://a.test'; Books = $script:Pages['gods-and-generals'] } }
        @((Find-Rows 'gods and generals').Books).Count | Should -Be $script:Pages['gods-and-generals'].Count
        Should -Invoke -ModuleName DlScripts Search-LibGen -Times 1 -Exactly
    }

    It 'stops at the page limit' {
        Mock -ModuleName DlScripts Search-LibGen { [pscustomobject]@{ Mirror = 'https://a.test'; Books = $script:Pages['calculus'] } }
        Find-Rows 'nothing exact' -Pages 3 | Out-Null
        Should -Invoke -ModuleName DlScripts Search-LibGen -Times 3 -Exactly
    }

    It 'keeps what it has when a later page fails, logging at DEBUG' {
        Mock -ModuleName DlScripts Search-LibGen {
            if ($Page -gt 1) { throw 'No Library Genesis mirror answered (tried: https://a.test)' }
            [pscustomobject]@{ Mirror = 'https://a.test'; Books = $script:Pages['calculus'] }
        }
        @((Find-Rows 'nothing exact').Books).Count | Should -Be $script:Pages['calculus'].Count
        Should -Invoke -ModuleName DlScripts Write-DlLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'DEBUG' -and $Message -like 'Page 2 from https://a.test failed*' }
    }

    It 'lets a failure of page 1 through' {
        Mock -ModuleName DlScripts Search-LibGen { throw 'No Library Genesis mirror answered (tried: x)' }
        { Find-Rows 'x' } | Should -Throw '*No Library Genesis mirror answered*'
    }

    It 'does not read further when page 1 is empty' {
        Mock -ModuleName DlScripts Search-LibGen { [pscustomobject]@{ Mirror = 'https://a.test'; Books = @() } }
        @((Find-Rows 'x').Books).Count | Should -Be 0
        Should -Invoke -ModuleName DlScripts Search-LibGen -Times 1 -Exactly
    }
}
