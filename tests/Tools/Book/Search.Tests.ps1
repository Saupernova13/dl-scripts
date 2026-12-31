# Paging LibGen: Find-BookRow over the real client, the mirrors being the fake HTTP handler.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Page { param([string]$Name) Get-DlFixture -Area libgen -Name "search-$Name.html" -Raw }
    function script:Get-Count { param([string]$Html) @(InModuleScope DlScripts -Parameters @{ Html = $Html } { ConvertFrom-LibGenSearchHtml -Html $Html }).Count }
    # Mirror a.test or b.test answering page -Number of a search.
    function script:Add-Page {
        param([string]$Mirror, [int]$Number, [string]$Html, [int]$Status = 200)
        $end = if ($Number -gt 1) { "&page=$Number\n" } else { 'filesuns=all\n' }
        $script:Http.AddRoute("^GET https://$Mirror/index\.php.*$end", (New-DlFakeResponse -Text $Html -Status $Status))
    }
    function script:Get-Asked {
        @($script:Http.GetRequests() | ForEach-Object { $uri = [uri][string]$_.Uri; "$($uri.Host)#$(if ($uri.Query -match 'page=(\d+)') { $Matches[1] } else { 1 })" })
    }
    function script:Find-Rows {
        param([string]$Query, [int]$Pages = 4)
        InModuleScope DlScripts -Parameters @{ Query = $Query; Pages = $Pages } {
            Find-BookRow -Mirrors @('https://a.test', 'https://b.test') -Query $Query -Language 'English' -Pages $Pages
        }
    }
}

Describe 'Find-BookRow' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Log = Join-Path $script:Root 'dl.log'
        InModuleScope DlScripts -Parameters @{ Log = $script:Log } { param($Log) Set-DlLogOption -Quiet:$true -FilePath $Log }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Http = Use-DlFakeHttp
        $script:Gods = Get-Page 'gods-and-generals'
        $script:Calc = Get-Page 'calculus'
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'reads later pages from the mirror that answered, drops repeated md5s and stops at an empty page' {
        $repeat = [regex]::Matches($script:Gods, '(?s)<tr>\s*<td.*?</tr>')[0].Value
        Add-Page 'a.test' 1 '' -Status 404
        Add-Page 'b.test' 1 $script:Gods
        Add-Page 'b.test' 2 ($script:Calc + $repeat)
        Add-Page 'b.test' 3 (Get-Page 'empty')
        $result = Find-Rows 'x'
        $result.Mirror | Should -Be 'https://b.test'
        @($result.Books).Count | Should -Be ((Get-Count $script:Gods) + (Get-Count $script:Calc))
        Get-Asked | Should -Be @('a.test#1', 'b.test#1', 'b.test#2', 'b.test#3')
    }

    It 'stops after page 1 when it already holds an exact title match' {
        Add-Page 'a.test' 1 $script:Gods
        @((Find-Rows 'gods and generals').Books).Count | Should -Be (Get-Count $script:Gods)
        Get-Asked | Should -Be @('a.test#1')
    }

    It 'stops at the page limit' {
        foreach ($page in 1..4) { Add-Page 'a.test' $page $script:Calc }
        Find-Rows 'nothing exact' -Pages 3 | Out-Null
        # The same rows again add nothing, but only the limit or an empty page ends the reading.
        Get-Asked | Should -Be @('a.test#1', 'a.test#2', 'a.test#3')
    }

    It 'keeps what it has when a later page fails, logging it' {
        Add-Page 'a.test' 1 $script:Calc
        Add-Page 'a.test' 2 '' -Status 404
        @((Find-Rows 'nothing exact').Books).Count | Should -Be (Get-Count $script:Calc)
        Get-Content -LiteralPath $script:Log -Raw | Should -Match 'DEBUG.*Page 2 from https://a\.test failed'
    }

    It 'lets a failure of page 1 through' {
        foreach ($mirror in 'a.test', 'b.test') { Add-Page $mirror 1 '' -Status 404 }
        { Find-Rows 'x' } | Should -Throw '*No Library Genesis mirror answered*'
    }

    It 'does not read further when page 1 is empty' {
        Add-Page 'a.test' 1 (Get-Page 'empty')
        @((Find-Rows 'x').Books).Count | Should -Be 0
        Get-Asked | Should -Be @('a.test#1')
    }
}
