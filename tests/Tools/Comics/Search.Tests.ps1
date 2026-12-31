# Finding the post: paging, picking and gathering a series, with the real GetComics client over the fake HTTP
# handler. The post-address cases read the trimmed page captures the client tests use.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Add-Page {
        param([string]$Path, [string]$Html, [int]$Status = 200)
        $script:Http.AddRoute("^GET https://getcomics\.org/$Path", (New-DlFakeResponse -Text $Html -Status $Status))
    }
    function script:Add-Search { param([string[]]$Row) Add-Page '\?s=' (New-DlGetComicsSearch -Row $Row) }
    function script:Get-Asked { @($script:Http.GetRequests() | ForEach-Object { ([string]$_.Uri) -replace '^https://getcomics\.org/', '' }) }
    function script:Get-Log { if (Test-Path -LiteralPath $script:Log) { Get-Content -LiteralPath $script:Log -Raw } }
    function script:Get-Selection {
        param([hashtable]$Arguments)
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Get-ComicSelection @Arguments }
    }
    function script:Start-SearchTest {
        $script:Root = New-DlTestRoot
        $script:Log = Join-Path $script:Root 'dl.log'
        InModuleScope DlScripts -Parameters @{ Log = $script:Log } { param($Log) Set-DlLogOption -Quiet:$true -FilePath $Log }
        $script:Http = Use-DlFakeHttp
    }
    function script:Stop-SearchTest {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }
}

Describe 'Find-ComicResult' {
    BeforeEach { Start-SearchTest; Mock -ModuleName DlScripts Wait-DlDelay { } }
    AfterEach { Stop-SearchTest }

    It 'follows the pages and stops when there is no next one, dropping repeated urls' {
        Add-Page '\?s=' (New-DlGetComicsSearch -Row 'A|a', 'B|b' -NextPage 2)
        Add-Page 'page/2/' (New-DlGetComicsSearch -Row 'B|b', 'C|c')
        @((InModuleScope DlScripts { Find-ComicResult -Query 'x' }).Url) | Should -Be @('a', 'b', 'c')
        @(Get-Asked).Count | Should -Be 2
    }

    It 'stops after three pages' {
        Add-Page '\?s=' (New-DlGetComicsSearch -Row 'T1|u1' -NextPage 2)
        foreach ($page in 2, 3, 4) { Add-Page "page/$page/" (New-DlGetComicsSearch -Row "T$page|u$page" -NextPage ($page + 1)) }
        @(InModuleScope DlScripts { Find-ComicResult -Query 'x' }).Count | Should -Be 3
        @(Get-Asked).Count | Should -Be 3
    }

    It 'keeps what it has when a later page fails' {
        Add-Page '\?s=' (New-DlGetComicsSearch -Row 'A|a' -NextPage 2)
        Add-Page 'page/2/' '' -Status 404
        @(InModuleScope DlScripts { Find-ComicResult -Query 'x' }).Count | Should -Be 1
        Get-Log | Should -Match 'GetComics page 2 failed'
    }

    It 'lets a failure of page 1 through' {
        Add-Page '\?s=' '' -Status 404
        { InModuleScope DlScripts { Find-ComicResult -Query 'x' } } | Should -Throw '*404*'
    }
}

Describe 'Get-ComicPick' {
    BeforeEach { Start-SearchTest }
    AfterEach { Stop-SearchTest }

    It 'tries a candidate without a direct download, then the next one' {
        Add-Page 'first' (New-DlGetComicsPost -Title 'First' -Files 0)
        Add-Page 'second' (New-DlGetComicsPost -Title 'Second')
        $ranked = @('first', 'second') | ForEach-Object { [pscustomobject]@{ Url = "https://getcomics.org/$_" } }
        (InModuleScope DlScripts -Parameters @{ Ranked = $ranked } { Get-ComicPick -Ranked $Ranked }).Candidate.Url | Should -Be 'https://getcomics.org/second'
    }

    It 'skips a post that cannot be read, and returns nothing when none of the top three has a download' {
        Add-Page 'broken' '' -Status 404
        foreach ($name in 'b', 'c') { Add-Page "$name`$" (New-DlGetComicsPost -Title 'No links' -Files 0) }
        $ranked = @('broken', 'b', 'c', 'd') | ForEach-Object { [pscustomobject]@{ Url = "https://getcomics.org/$_" } }
        InModuleScope DlScripts -Parameters @{ Ranked = $ranked } { Get-ComicPick -Ranked $Ranked } | Should -BeNullOrEmpty
        @(Get-Asked).Count | Should -Be 3
        Get-Log | Should -Match 'Could not read https://getcomics.org/broken'
    }
}

Describe 'Get-ComicSelection' {
    BeforeEach { Start-SearchTest }
    AfterEach { Stop-SearchTest }

    It 'ranks the search results and picks the best with a download' {
        Add-Search 'Saga (2012)|https://getcomics.org/saga/'
        Add-Page 'saga/' (New-DlGetComicsPost -Title 'Saga (2012)' -Files 2)
        $selection = Get-Selection @{ Query = 'saga' }
        $selection.Pick.Candidate.Url | Should -Be 'https://getcomics.org/saga/'
        @($selection.Pick.Post.Items).Count | Should -Be 2
        @($selection.Ranked).Count | Should -Be 1
        @($selection.Results).Count | Should -Be 1
    }

    It 'takes a getcomics.org post url as the query without searching' {
        Add-Page 'dc/elektra/' (Get-DlFixture -Area getcomics -Name 'post-main-server-elektra-saga.html' -Raw)
        $selection = Get-Selection @{ Query = 'https://getcomics.org/dc/elektra/' }
        $selection.Pick.Post.Title | Should -Be 'The Elektra Saga #1 - 4 (1984)'
        $selection.Pick.Candidate.Series | Should -Be 'The Elektra Saga'
        @($selection.Results).Count | Should -Be 0
        Get-Asked | Should -Be 'dc/elektra/'
    }

    It 'gives no pick for a post url with only external hosts, and no candidate for an empty page' {
        Add-Page 'x/' (New-DlGetComicsPost -Title 'External only' -Files 0)
        Add-Page 'empty/' '<html></html>'
        $selection = Get-Selection @{ Query = 'https://getcomics.org/x/' }
        @($selection.Ranked).Count | Should -Be 1
        $selection.Pick | Should -BeNullOrEmpty
        @((Get-Selection @{ Query = 'https://getcomics.org/empty/' }).Ranked).Count | Should -Be 0
    }

    It '--pick takes candidate n, and rejects a number outside the ranking' {
        Add-Search 'Saga (2012)|https://getcomics.org/one/', 'Saga (2013)|https://getcomics.org/two/'
        foreach ($name in 'one', 'two') { Add-Page "$name/" (New-DlGetComicsPost -Title $name) }
        (Get-Selection @{ Query = 'saga'; Pick = 2 }).Pick.Candidate.Url | Should -Be 'https://getcomics.org/two/'
        foreach ($pick in 0, 3) {
            $failure = try { Get-Selection @{ Query = 'saga'; Pick = $pick }; $null } catch { $_.Exception }
            $failure.Message | Should -BeLike '--pick must be between 1 and 2*'
            InModuleScope DlScripts -Parameters @{ F = $failure } { Test-DlUsageError -Exception $F } | Should -BeTrue
        }
    }

    It 'gives no pick when the chosen candidate has no direct download' {
        Add-Search 'Saga (2012)|https://getcomics.org/one/'
        Add-Page 'one/' (New-DlGetComicsPost -Title 'Saga (2012)' -Files 0)
        (Get-Selection @{ Query = 'saga'; Pick = 1 }).Pick | Should -BeNullOrEmpty
    }
}

Describe 'Get-ComicSeriesPostList' {
    BeforeEach {
        Start-SearchTest
        $script:Results = @('Hush #3 (2020)|c', 'Hush #2 (2020)|b', 'Hush #1 (2020)|a', 'Hush Money (2010)|x') | ForEach-Object {
            $title, $name = $_ -split '\|'
            [pscustomobject]@{ Title = $title; Url = "https://getcomics.org/$name/" }
        }
        $script:Pick = [pscustomobject]@{ Candidate = [pscustomobject]@{ Series = 'Hush' }; Post = [pscustomobject]@{ Url = 'https://getcomics.org/c/' } }
        function script:Get-Posts {
            InModuleScope DlScripts -Parameters @{ Pick = $script:Pick; Results = $script:Results } { Get-ComicSeriesPostList -Pick $Pick -Results $Results }
        }
    }
    AfterEach { Stop-SearchTest }

    It 'gathers the series oldest first, reusing the picked post and skipping an unreadable one' {
        Add-Page 'a/' (New-DlGetComicsPost -Title 'Hush #1 (2020)')
        Add-Page 'b/' '' -Status 404
        @((Get-Posts).Url) | Should -Be @('https://getcomics.org/a/', 'https://getcomics.org/c/')
        Get-Asked | Should -Be @('a/', 'b/')
    }

    It 'skips the posts that have no direct download, and says so' {
        foreach ($name in 'a', 'b') { Add-Page "$name/" (New-DlGetComicsPost -Title 'No links' -Files 0) }
        @(Get-Posts).Count | Should -Be 1
        @((Get-Log) -split "`n" | Where-Object { $_ -match 'Skipping.*no direct download' }).Count | Should -Be 2
    }
}
