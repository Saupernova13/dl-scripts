BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
    function script:Find-Match {
        param([string]$Query, [object[]]$Results, [switch]$Strict)
        @(Invoke-Module 'Get-TvKissKHMatch' @{ Query = $Query; Result = $Results; Strict = [bool]$Strict }) | Select-Object -First 1
    }
    $script:Search = @(InModuleScope DlScripts -Parameters @{ Text = (Get-DlFixture -Area kisskh -Name 'search-bad-buddy.json' -Raw) } { ConvertFrom-KissKHJsonList -Text $Text })
}

Describe 'Get-TvKissKHMatch' {
    It 'normalizes case, a trailing year, punctuation and whitespace' {
        Invoke-Module 'ConvertTo-TvTitleKey' @{ Title = '  Bad   Buddy! ' } | Should -Be 'bad buddy'
        Invoke-Module 'ConvertTo-TvTitleKey' @{ Title = 'Hidden Love (2023)' } | Should -Be 'hidden love'
        Invoke-Module 'ConvertTo-TvTitleKey' @{ Title = 'Mr. Bad' } | Should -Be 'mr bad'
    }

    It 'parses the whole search fixture as 50 results' {
        $script:Search.Count | Should -Be 50
    }

    It 'strict: Bad Buddy gives id 4540, whatever the case or punctuation' {
        (Find-Match 'Bad Buddy' $script:Search -Strict).id | Should -Be 4540
        (Find-Match 'bad buddy!' $script:Search -Strict).id | Should -Be 4540
    }

    It 'strict: a partial title is not a match' {
        Find-Match 'Bad' $script:Search -Strict | Should -BeNullOrEmpty
    }

    It 'strict: a title with a trailing year matches the bare query' {
        $results = @([pscustomobject]@{ id = 1; title = 'Hidden Love (2023)' }, [pscustomobject]@{ id = 2; title = 'Hidden Love 2' })
        (Find-Match 'Hidden Love' $results -Strict).id | Should -Be 1
    }

    It 'returns nothing for an empty result set or an empty query' {
        Find-Match 'Bad Buddy' @() -Strict | Should -BeNullOrEmpty
        Find-Match '!!' $script:Search | Should -BeNullOrEmpty
    }

    It 'non-strict ranks exact > prefix > all words, ties by API order' {
        $results = @(
            [pscustomobject]@{ id = 1; title = 'The Bad Mother' },
            [pscustomobject]@{ id = 2; title = 'Bad Mother Returns' },
            [pscustomobject]@{ id = 3; title = 'Bad Mother' },
            [pscustomobject]@{ id = 4; title = 'Bad Mother Again' },
            [pscustomobject]@{ id = 5; title = 'Badminton Mother' }
        )
        $ids = @(Invoke-Module 'Get-TvKissKHMatch' @{ Query = 'bad mother'; Result = $results } | ForEach-Object { $_.id })
        $ids -join ',' | Should -Be '3,2,4,1'
    }

    It 'non-strict: word match is order-independent, a prefix ends on a word boundary, unrelated titles do not match' {
        (Find-Match 'mother bad' @([pscustomobject]@{ id = 9; title = 'Bad Mother' })).id | Should -Be 9
        Find-Match 'bad' @([pscustomobject]@{ id = 9; title = 'Badminton' }) | Should -BeNullOrEmpty
        Find-Match 'Breaking Bad Season Nine' $script:Search | Should -BeNullOrEmpty
    }
}

Describe 'Test-TvKissKHFallback' {
    It 'falls back when there are no torrents' {
        Invoke-Module 'Test-TvKissKHFallback' @{ Torrent = @(); MinSeeders = 5 } | Should -Not -BeNullOrEmpty
    }

    It 'falls back when the best torrent is under minSeeders, naming the numbers' {
        $torrents = @([pscustomobject]@{ Seeders = 2 }, [pscustomobject]@{ Seeders = 900 })
        Invoke-Module 'Test-TvKissKHFallback' @{ Torrent = $torrents; MinSeeders = 5 } | Should -Be 'TPB best has 2 seeds (< 5)'
    }

    It 'stays on the torrent at exactly minSeeders and with healthy seeds' {
        Invoke-Module 'Test-TvKissKHFallback' @{ Torrent = @([pscustomobject]@{ Seeders = 5 }); MinSeeders = 5 } | Should -BeNullOrEmpty
        Invoke-Module 'Test-TvKissKHFallback' @{ Torrent = @([pscustomobject]@{ Seeders = 488 }); MinSeeders = 5 } | Should -BeNullOrEmpty
    }
}
