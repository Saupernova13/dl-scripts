BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Read-Page { param([string]$Name) Get-DlFixture -Area getcomics -Name $Name -Raw }
    function script:New-Search {
        param($Results, [bool]$HasNext = $false)
        [pscustomobject]@{ Results = @($Results); HasNext = $HasNext }
    }
    function script:New-Row { param([string]$Title, [string]$Url) [pscustomobject]@{ Title = $Title; Url = $Url } }
    function script:New-Post {
        param([string]$Title, [int]$Items = 1, [string]$Url = 'u')
        $list = @()
        for ($i = 1; $i -le $Items; $i++) { $list += [pscustomobject]@{ Label = "item $i"; DlsUrl = "https://getcomics.org/dls/$i"; SizeBytes = 1MB } }
        [pscustomobject]@{ Url = $Url; Title = $Title; Size = '1 MB'; Items = $list }
    }
}

Describe 'Find-ComicResult' {
    BeforeEach { Mock -ModuleName DlScripts Write-DlLog { } }

    It 'follows the pages and stops when there is no next one, dropping repeated urls' {
        $pages = @{ 1 = (New-Search @((New-Row 'A' 'a'), (New-Row 'B' 'b')) $true); 2 = (New-Search @((New-Row 'B' 'b'), (New-Row 'C' 'c')) $false) }
        Mock -ModuleName DlScripts Search-GetComics { $pages[$Page] }
        $results = @(InModuleScope DlScripts { Find-ComicResult -Query 'x' })
        @($results.Url) | Should -Be @('a', 'b', 'c')
        Should -Invoke -ModuleName DlScripts Search-GetComics -Times 2 -Exactly
    }

    It 'stops after three pages' {
        Mock -ModuleName DlScripts Search-GetComics { New-Search @((New-Row "T$Page" "u$Page")) $true }
        @(InModuleScope DlScripts { Find-ComicResult -Query 'x' }).Count | Should -Be 3
        Should -Invoke -ModuleName DlScripts Search-GetComics -Times 3 -Exactly
    }

    It 'keeps what it has when a later page fails, and lets a failure of page 1 through' {
        Mock -ModuleName DlScripts Search-GetComics { if ($Page -gt 1) { throw 'timeout' }; New-Search @((New-Row 'A' 'a')) $true }
        @(InModuleScope DlScripts { Find-ComicResult -Query 'x' }).Count | Should -Be 1
        Should -Invoke -ModuleName DlScripts Write-DlLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'WARN' -and $Message -like 'GetComics page 2 failed*' }
        Mock -ModuleName DlScripts Search-GetComics { throw 'down' }
        { InModuleScope DlScripts { Find-ComicResult -Query 'x' } } | Should -Throw 'down'
    }
}

Describe 'Get-ComicPick' {
    BeforeEach { Mock -ModuleName DlScripts Write-DlLog { } }

    It 'tries a candidate without a direct download, then the next one' {
        Mock -ModuleName DlScripts Get-GetComicsPost { if ($Url -eq 'second') { New-Post 'Second' 1 } else { New-Post 'First' 0 } }
        $ranked = @([pscustomobject]@{ Url = 'first' }, [pscustomobject]@{ Url = 'second' })
        (InModuleScope DlScripts -Parameters @{ Ranked = $ranked } { Get-ComicPick -Ranked $Ranked }).Candidate.Url | Should -Be 'second'
    }

    It 'skips a post that cannot be read, and returns nothing when none of the top three has a download' {
        Mock -ModuleName DlScripts Get-GetComicsPost { if ($Url -eq 'broken') { throw 'HTTP 500' }; New-Post 'No links' 0 }
        $ranked = @('broken', 'b', 'c', 'd') | ForEach-Object { [pscustomobject]@{ Url = $_ } }
        InModuleScope DlScripts -Parameters @{ Ranked = $ranked } { Get-ComicPick -Ranked $Ranked } | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DlScripts Get-GetComicsPost -Times 3 -Exactly
        Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'WARN' -and $Message -like 'Could not read broken*' } -Times 1 -Exactly
    }
}

Describe 'Get-ComicSelection' {
    BeforeEach { Mock -ModuleName DlScripts Write-DlLog { } }

    It 'ranks the search results and picks the best with a download' {
        Mock -ModuleName DlScripts Search-GetComics { New-Search @((New-Row 'Saga (2012)' 'saga')) }
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post 'Saga (2012)' 2 'saga' }
        $selection = InModuleScope DlScripts { Get-ComicSelection -Query 'saga' }
        $selection.Pick.Candidate.Url | Should -Be 'saga'
        @($selection.Ranked).Count | Should -Be 1
        @($selection.Results).Count | Should -Be 1
    }

    It 'takes a getcomics.org post url as the query without searching' {
        Mock -ModuleName DlScripts Search-GetComics { throw 'must not search' }
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post 'The Elektra Saga #1 - 4 (1984)' 1 $Url }
        $selection = InModuleScope DlScripts { Get-ComicSelection -Query 'https://getcomics.org/dc/elektra/' }
        $selection.Pick.Post.Title | Should -Be 'The Elektra Saga #1 - 4 (1984)'
        $selection.Pick.Candidate.Series | Should -Be 'The Elektra Saga'
        @($selection.Results).Count | Should -Be 0
    }

    It 'gives no pick for a post url with only external hosts, and no candidate for an empty page' {
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post 'External only' 0 $Url }
        $selection = InModuleScope DlScripts { Get-ComicSelection -Query 'https://getcomics.org/x/' }
        @($selection.Ranked).Count | Should -Be 1
        $selection.Pick | Should -BeNullOrEmpty
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post '' 0 $Url }
        @((InModuleScope DlScripts { Get-ComicSelection -Query 'https://getcomics.org/x/' }).Ranked).Count | Should -Be 0
    }

    It '--pick takes candidate n, and rejects a number outside the ranking' {
        Mock -ModuleName DlScripts Search-GetComics { New-Search @((New-Row 'Saga (2012)' 'one'), (New-Row 'Saga (2013)' 'two')) }
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post "Post $Url" 1 $Url }
        (InModuleScope DlScripts { Get-ComicSelection -Query 'saga' -Pick 2 }).Pick.Candidate.Url | Should -Be 'two'
        foreach ($pick in 0, 3) {
            $failure = try { InModuleScope DlScripts -Parameters @{ Pick = $pick } { Get-ComicSelection -Query 'saga' -Pick $Pick }; $null } catch { $_.Exception }
            $failure.Message | Should -BeLike '--pick must be between 1 and 2*'
            InModuleScope DlScripts -Parameters @{ F = $failure } { Test-DlUsageError -Exception $F } | Should -BeTrue
        }
    }

    It 'gives no pick when the chosen candidate has no direct download' {
        Mock -ModuleName DlScripts Search-GetComics { New-Search @((New-Row 'Saga (2012)' 'one')) }
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post 'Saga (2012)' 0 'one' }
        (InModuleScope DlScripts { Get-ComicSelection -Query 'saga' -Pick 1 }).Pick | Should -BeNullOrEmpty
    }
}

Describe 'Get-ComicSeriesPostList' {
    BeforeEach { Mock -ModuleName DlScripts Write-DlLog { } }

    It 'gathers the series oldest first, reusing the picked post and skipping unreadable or link-less ones' {
        $results = @((New-Row 'Hush #3 (2020)' 'c'), (New-Row 'Hush #2 (2020)' 'b'), (New-Row 'Hush #1 (2020)' 'a'), (New-Row 'Hush Money (2010)' 'x'))
        $pick = [pscustomobject]@{ Candidate = [pscustomobject]@{ Series = 'Hush' }; Post = (New-Post 'Hush #3 (2020)' 1 'c') }
        Mock -ModuleName DlScripts Get-GetComicsPost { if ($Url -eq 'b') { throw 'HTTP 500' }; New-Post "Post $Url" 1 $Url }
        $posts = @(InModuleScope DlScripts -Parameters @{ Pick = $pick; Results = $results } { Get-ComicSeriesPostList -Pick $Pick -Results $Results })
        @($posts.Url) | Should -Be @('a', 'c')
        Should -Invoke -ModuleName DlScripts Get-GetComicsPost -Times 2 -Exactly
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post 'No links' 0 $Url }
        @(InModuleScope DlScripts -Parameters @{ Pick = $pick; Results = $results } { Get-ComicSeriesPostList -Pick $Pick -Results $Results }).Count | Should -Be 1
        Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'WARN' -and $Message -like 'Skipping*no direct download' } -Times 2 -Exactly
    }
}
