BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $script:Rows = @{}
    foreach ($name in 'gods-and-generals', 'calculus') {
        $html = Get-DlFixture -Area libgen -Name "search-$name.html" -Raw
        $rows = InModuleScope DlScripts -Parameters @{ Html = $html } { ConvertFrom-LibGenSearchHtml -Html $Html }
        $script:Rows[$name] = @($rows | ForEach-Object { $_ })
    }
    function script:Select-Books {
        param($Books, [string]$Query)
        $found = InModuleScope DlScripts -Parameters @{ Books = $Books; Query = $Query } {
            Select-LibGenBook -Books $Books -Query $Query -Language 'English' -NovelFormats @('epub', 'azw3', 'mobi', 'pdf') -TextbookFormats @('pdf', 'epub', 'djvu')
        }
        return @($found | ForEach-Object { $_ })
    }
    function script:New-Row {
        param([string]$Title, [string]$Collection, [string]$Ext = 'pdf', [int]$Year = 0, [string]$Md5 = ([guid]::NewGuid().ToString('N')))
        [pscustomobject]@{ Md5 = $Md5; Title = $Title; Series = ''; Author = 'Herbert, Frank'; Year = $Year; Language = 'English'; Ext = $Ext; Collection = $Collection }
    }
}

Describe 'Select-LibGenBook' {
    It 'picks the Shaara novel for gods and generals' {
        $r = Select-Books $script:Rows['gods-and-generals'] 'gods and generals'
        $r.Count | Should -BeGreaterThan 0
        $r[0].Kind | Should -Be 'novel'
        $r[0].Ext | Should -Be 'epub'
        $r[0].Author | Should -Match 'Shaara'
        $r[0].Title | Should -Match '^Gods (&|and) Generals$'
        @($r | Select-Object -First 5 | Where-Object { $_.Author -match 'Liardon' }).Count | Should -Be 0
    }

    It 'shelves by the vote of every matching row, not the one best row (the Dune case)' {
        $books = @((New-Row 'Dune' 'l'), (New-Row 'Children of Dune' 'f'), (New-Row 'Dune Messiah' 'f'))
        $r = Select-Books $books 'dune herbert'
        $r[0].Title | Should -Be 'Dune'
        $r[0].Kind | Should -Be 'novel'
    }

    It 'picks a pdf textbook for the calculus query' {
        $r = Select-Books $script:Rows['calculus'] 'stewart calculus early transcendentals'
        $r[0].Kind | Should -Be 'textbook'
        $r[0].Ext | Should -Be 'pdf'
    }

    It 'returns nothing for a nonsense query or no rows' {
        (Select-Books $script:Rows['gods-and-generals'] 'zzqx plugh xyzzy').Count | Should -Be 0
        (Select-Books @() 'dune').Count | Should -Be 0
    }

    It 'prefers the first format in the shelf order, then the newest year, and drops other formats' {
        $books = @((New-Row 'Dune' 'f' 'pdf' 2000), (New-Row 'Dune' 'f' 'epub' 1990), (New-Row 'Dune' 'f' 'epub' 2005), (New-Row 'Dune' 'f' 'djvu' 2010))
        $r = Select-Books $books 'dune'
        @($r | ForEach-Object { "$($_.Ext) $($_.Year)" }) | Should -Be @('epub 2005', 'epub 1990', 'pdf 2000')
    }

    It 'prefers the row whose title has fewer extra words' {
        $books = @((New-Row 'Dune Messiah' 'f' 'epub'), (New-Row 'Dune' 'f' 'epub'))
        (Select-Books $books 'dune')[0].Title | Should -Be 'Dune'
    }

    It 'prefers rows in the wanted language, falling back to all when none match' {
        $french = New-Row 'Dune' 'f' 'epub'
        $french.Language = 'French'
        (Select-Books @($french, (New-Row 'Dune Messiah' 'f' 'epub')) 'dune')[0].Title | Should -Be 'Dune Messiah'
        (Select-Books @($french) 'dune')[0].Language | Should -Be 'French'
    }

    It 'orders equal rows by md5, whatever order they arrive in' {
        $a = New-Row 'Dune' 'f' 'epub' 2000 'aaaa'
        $b = New-Row 'Dune' 'f' 'epub' 2000 'bbbb'
        (Select-Books @($b, $a) 'dune' | ForEach-Object { $_.Md5 }) | Should -Be @('aaaa', 'bbbb')
        (Select-Books @($a, $b) 'dune' | ForEach-Object { $_.Md5 }) | Should -Be @('aaaa', 'bbbb')
    }
}

Describe 'Test-LibGenExactHit' {
    It 'is true for a row in the language that matches every word with no extra title words' {
        $books = @((New-Row 'Dune Messiah' 'f'), (New-Row 'Dune' 'f'))
        InModuleScope DlScripts -Parameters @{ Books = $books } { Test-LibGenExactHit -Books $Books -Query 'dune' -Language 'English' } | Should -BeTrue
    }

    It 'is false when only longer titles match, or the exact row is in another language' {
        $french = New-Row 'Dune' 'f'
        $french.Language = 'French'
        InModuleScope DlScripts -Parameters @{ Books = @((New-Row 'Dune Messiah' 'f')) } { Test-LibGenExactHit -Books $Books -Query 'dune' -Language 'English' } | Should -BeFalse
        InModuleScope DlScripts -Parameters @{ Books = @($french) } { Test-LibGenExactHit -Books $Books -Query 'dune' -Language 'English' } | Should -BeFalse
        InModuleScope DlScripts { Test-LibGenExactHit -Books @() -Query 'dune' -Language 'English' } | Should -BeFalse
    }
}

Describe 'Get-BookToken' {
    It 'lowercases, splits on punctuation and drops stopwords' {
        InModuleScope DlScripts { @(Get-BookToken -Text 'The Lord of the Rings: Fellowship!') } | Should -Be @('lord', 'rings', 'fellowship')
        @(InModuleScope DlScripts { Get-BookToken -Text '  ' }).Count | Should -Be 0
    }
}
