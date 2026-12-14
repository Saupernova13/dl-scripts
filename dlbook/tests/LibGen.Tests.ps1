# Offline tests for the Library Genesis client: parsing, ranking, author and path formatting.
# Nothing here touches the network; the fixtures are captures of real pages.

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:Lib  = Join-Path (Split-Path -Parent $script:Root) 'lib'
    . (Join-Path $script:Lib 'Platform.ps1')
    . (Join-Path $script:Lib 'MediaFolders.ps1')
    . (Join-Path $script:Root 'LibGen.ps1')
    function Write-Log { param([string]$Message, [string]$Level = 'INFO') }

    function Read-Fixture {
        param([string]$Name)
        return [System.IO.File]::ReadAllText((Join-Path (Join-Path $PSScriptRoot 'fixtures') $Name), [System.Text.Encoding]::UTF8)
    }
    $script:Gods  = @(ConvertFrom-LibGenSearch (Read-Fixture 'search-gods-and-generals.html'))
    $script:Calc  = @(ConvertFrom-LibGenSearch (Read-Fixture 'search-calculus.html'))
    $script:Novel = @('epub', 'azw3', 'mobi', 'pdf')
    $script:Text  = @('pdf', 'epub', 'djvu')
}

Describe 'ConvertFrom-LibGenSearch' {
    It 'parses the first calculus row' {
        $script:Calc.Count | Should -BeGreaterThan 20
        $b = $script:Calc[0]
        $b.Series     | Should -Be "Stewart's Calculus Series"
        $b.Title      | Should -Be 'Calculus: Early Transcendentals'
        $b.Year       | Should -Be 2007
        $b.Ext        | Should -Be 'pdf'
        $b.Collection | Should -Be 'l'
        $b.Kind       | Should -Be 'textbook'
        $b.Md5        | Should -Be 'ae7190f2e7ed196d93fd43485f2f7759'
        $b.Size       | Should -Be '24 MB'
    }

    It 'keeps only fiction and non-fiction rows' {
        $script:Gods.Count | Should -BeGreaterThan 10
        @($script:Gods | Where-Object { $_.Collection -notin 'f', 'l' }).Count | Should -Be 0
        @($script:Gods | Where-Object { $_.Collection -eq 'f' }).Count | Should -BeGreaterThan 0
    }

    It 'returns nothing for a no-results page' {
        @(ConvertFrom-LibGenSearch (Read-Fixture 'search-empty.html')).Count | Should -Be 0
    }
}

Describe 'Get-LibGenDownloadUrl' {
    It 'builds the absolute get.php url' {
        Get-LibGenDownloadUrl -Html (Read-Fixture 'ads-d995eb4a.html') -Mirror 'https://libgen.la' |
            Should -Be 'https://libgen.la/get.php?md5=d995eb4a7734dfc23d6d527588e0f6a5&key=VIBYGGOPGOPFZPAP'
    }
    It 'decodes &amp; and returns null when there is no link' {
        Get-LibGenDownloadUrl -Html '<a href="get.php?md5=d995eb4a7734dfc23d6d527588e0f6a5&amp;key=K1">' -Mirror 'https://x.test/' |
            Should -Be 'https://x.test/get.php?md5=d995eb4a7734dfc23d6d527588e0f6a5&key=K1'
        Get-LibGenDownloadUrl -Html '<html></html>' -Mirror 'https://x.test' | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-LibGenSearch' {
    It 'reads later pages, drops repeated md5s and stops at an empty page' {
        Mock Get-LibGenPage {
            if ($Url -match '&page=2$') { return (Read-Fixture 'search-calculus.html') }
            if ($Url -match '&page=3$') { return (Read-Fixture 'search-empty.html') }
            return (Read-Fixture 'search-gods-and-generals.html')
        }
        $r = Invoke-LibGenSearch -Mirrors @('https://libgen.la') -Query 'x'
        $r.Mirror | Should -Be 'https://libgen.la'
        $r.Books.Count | Should -Be ($script:Gods.Count + $script:Calc.Count)
        Should -Invoke Get-LibGenPage -Times 3 -Exactly
    }

    It 'stops after page 1 when it already holds an exact title match' {
        Mock Get-LibGenPage { return (Read-Fixture 'search-gods-and-generals.html') }
        $r = Invoke-LibGenSearch -Mirrors @('https://libgen.la') -Query 'gods and generals' -Language 'English'
        $r.Books.Count | Should -Be $script:Gods.Count
        Should -Invoke Get-LibGenPage -Times 1 -Exactly
    }
}

Describe 'Select-LibGenBook' {
    It 'picks the Shaara novel for gods and generals' {
        $r = @(Select-LibGenBook -Books $script:Gods -Query 'gods and generals' -Language 'English' -NovelFormats $script:Novel -TextbookFormats $script:Text)
        $r.Count | Should -BeGreaterThan 0
        $r[0].Kind | Should -Be 'novel'
        $r[0].Ext  | Should -Be 'epub'
        $r[0].Author | Should -Match 'Shaara'
        $r[0].Title | Should -Match '^Gods (&|and) Generals$'
        @($r | Select-Object -First 5 | Where-Object { $_.Author -match 'Liardon' }).Count | Should -Be 0
    }

    It 'shelves by the vote of every matching row, not the one best row' {
        $mk = { param($t, $c) [PSCustomObject]@{ Md5 = [guid]::NewGuid().ToString('N'); Title = $t; Series = ''; Author = 'Herbert, Frank'; Year = 0; Language = 'English'; Ext = 'pdf'; Collection = $c } }
        $books = @((& $mk 'Dune' 'l'), (& $mk 'Children of Dune' 'f'), (& $mk 'Dune Messiah' 'f'))
        $r = @(Select-LibGenBook -Books $books -Query 'dune herbert' -Language 'English' -NovelFormats $script:Novel -TextbookFormats $script:Text)
        $r[0].Title | Should -Be 'Dune'
        $r[0].Kind  | Should -Be 'novel'
    }

    It 'picks a pdf textbook for the calculus query' {
        $r = @(Select-LibGenBook -Books $script:Calc -Query 'stewart calculus early transcendentals' -Language 'English' -NovelFormats $script:Novel -TextbookFormats $script:Text)
        $r[0].Kind | Should -Be 'textbook'
        $r[0].Ext  | Should -Be 'pdf'
    }

    It 'returns nothing for a nonsense query' {
        @(Select-LibGenBook -Books $script:Gods -Query 'zzqx plugh xyzzy' -Language 'English' -NovelFormats $script:Novel -TextbookFormats $script:Text).Count | Should -Be 0
    }
}

Describe 'Format-BookAuthor' {
    It 'formats <In>' -ForEach @(
        @{ In = 'Shaara, Jeff';                   Out = 'Jeff Shaara' }
        @{ In = 'James (James Stewart) Stewart';  Out = 'James Stewart' }
        @{ In = 'Stewart, James; Clegg, Daniel';  Out = 'James Stewart' }
        @{ In = 'James Stewart, Daniel K. Clegg'; Out = 'James Stewart' }
        @{ In = '';                               Out = 'Unknown Author' }
    ) {
        Format-BookAuthor -Author $In | Should -Be $Out
    }
}

Describe 'Get-BookTargetPath' {
    It 'files a novel under Novels' {
        $b = [PSCustomObject]@{ Kind = 'novel'; Author = 'Shaara, Jeff'; Title = 'Gods & Generals'; Year = 1996; Ext = 'epub'; Md5 = 'x' }
        Get-BookTargetPath -Root (Join-DlPath 'root' 'Books') -Book $b |
            Should -Be (Join-DlPath 'root' 'Books' 'Novels' 'Jeff Shaara' 'Gods & Generals - Jeff Shaara (1996).epub')
    }
    It 'files a textbook under Textbooks and omits a zero year' {
        $b = [PSCustomObject]@{ Kind = 'textbook'; Author = 'James (James Stewart) Stewart'; Title = 'Calculus: Early Transcendentals'; Year = 0; Ext = 'pdf'; Md5 = 'x' }
        Get-BookTargetPath -Root 'root' -Book $b |
            Should -Be (Join-DlPath 'root' 'Textbooks' 'James Stewart' 'Calculus Early Transcendentals - James Stewart.pdf')
    }
    It 'title-cases an all-caps title' {
        $b = [PSCustomObject]@{ Kind = 'novel'; Author = 'William Golding'; Title = 'LORD OF THE FLIES'; Year = 2010; Ext = 'epub'; Md5 = 'x' }
        Get-BookTargetPath -Root 'root' -Book $b |
            Should -Be (Join-DlPath 'root' 'Novels' 'William Golding' 'Lord Of The Flies - William Golding (2010).epub')
    }
}
