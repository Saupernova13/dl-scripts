# Offline tests for the Library Genesis client. The fixtures are captures of real pages.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $script:Gods = Get-DlFixture -Area libgen -Name 'search-gods-and-generals.html' -Raw
    $script:Calc = Get-DlFixture -Area libgen -Name 'search-calculus.html' -Raw
    $script:Empty = Get-DlFixture -Area libgen -Name 'search-empty.html' -Raw
    $script:Ads = Get-DlFixture -Area libgen -Name 'ads-d995eb4a.html' -Raw
    function script:Convert-Page {
        param([string]$Html)
        $rows = InModuleScope DlScripts -Parameters @{ Html = $Html } { ConvertFrom-LibGenSearchHtml -Html $Html }
        return @($rows | ForEach-Object { $_ })
    }
}

Describe 'ConvertFrom-LibGenSearchHtml' {
    It 'parses the first calculus row' {
        $rows = @(Convert-Page $script:Calc)
        $rows.Count | Should -BeGreaterThan 20
        $row = $rows[0]
        $row.Series | Should -Be "Stewart's Calculus Series"
        $row.Title | Should -Be 'Calculus: Early Transcendentals'
        $row.Year | Should -Be 2007
        $row.Ext | Should -Be 'pdf'
        $row.Collection | Should -Be 'l'
        $row.Md5 | Should -Be 'ae7190f2e7ed196d93fd43485f2f7759'
        $row.Size | Should -Be '24 MB'
    }

    It 'keeps only fiction and non-fiction rows' {
        $rows = @(Convert-Page $script:Gods)
        $rows.Count | Should -BeGreaterThan 10
        @($rows | Where-Object { $_.Collection -notin 'f', 'l' }).Count | Should -Be 0
        @($rows | Where-Object { $_.Collection -eq 'f' }).Count | Should -BeGreaterThan 0
    }

    It 'returns nothing for a no-results page' {
        @(Convert-Page $script:Empty).Count | Should -Be 0
        @(Convert-Page '').Count | Should -Be 0
    }
}

Describe 'ConvertFrom-LibGenAdsHtml' {
    It 'builds the absolute get.php url' {
        InModuleScope DlScripts -Parameters @{ Html = $script:Ads } { ConvertFrom-LibGenAdsHtml -Html $Html -Mirror 'https://libgen.la' } |
            Should -Be 'https://libgen.la/get.php?md5=d995eb4a7734dfc23d6d527588e0f6a5&key=VIBYGGOPGOPFZPAP'
    }

    It 'decodes &amp;, tolerates a trailing slash on the mirror and returns null when there is no link' {
        $html = '<a href="get.php?md5=d995eb4a7734dfc23d6d527588e0f6a5&amp;key=K1">'
        InModuleScope DlScripts -Parameters @{ Html = $html } { ConvertFrom-LibGenAdsHtml -Html $Html -Mirror 'https://x.test/' } |
            Should -Be 'https://x.test/get.php?md5=d995eb4a7734dfc23d6d527588e0f6a5&key=K1'
        InModuleScope DlScripts { ConvertFrom-LibGenAdsHtml -Html '<html></html>' -Mirror 'https://x.test' } | Should -BeNullOrEmpty
    }
}

Describe 'Search-LibGen' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Log = Join-Path $script:Root 'dl.log'
        InModuleScope DlScripts -Parameters @{ Path = $script:Log } { Set-DlLogOption -FilePath $Path }
        $script:Http = Use-DlFakeHttp
        Mock -ModuleName DlScripts Wait-DlDelay { }
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'asks the mirror for the exact search url, and for a later page' {
        # The route matches the URI as sent; the recorded one is shown unescaped.
        $first = 'GET https://libgen.la/index.php?req=gods%20%26%20generals&topics%5B%5D=l&topics%5B%5D=f&res=100&filesuns=all'
        $third = 'GET https://libgen.la/index.php?req=x&topics%5B%5D=l&topics%5B%5D=f&res=100&filesuns=all&page=3'
        foreach ($sent in $first, $third) { $script:Http.AddRoute([regex]::Escape($sent) + '\n', (New-DlFakeResponse -Text $script:Empty)) }
        InModuleScope DlScripts { Search-LibGen -Mirrors @('https://libgen.la/') -Query 'gods & generals' | Out-Null }
        InModuleScope DlScripts { Search-LibGen -Mirrors @('https://libgen.la') -Query 'x' -Page 3 | Out-Null }
        @($script:Http.GetRequests()).Count | Should -Be 2
    }

    It 'returns the first mirror that answers and warns about each one that does not' {
        $script:Http.AddRoute('https://dead', (New-DlFakeResponse -Fault))
        $script:Http.AddRoute('https://libgen\.li', (New-DlFakeResponse -Text $script:Gods))
        $result = InModuleScope DlScripts { Search-LibGen -Mirrors @('https://dead.one', 'https://dead.two', 'https://libgen.li') -Query 'gods and generals' }
        $result.Mirror | Should -Be 'https://libgen.li'
        @($result.Books).Count | Should -BeGreaterThan 10
        $warnings = @(Get-Content -LiteralPath $script:Log | Where-Object { $_ -like '*`[WARN`]*' })
        $warnings.Count | Should -Be 2
        $warnings[0] | Should -BeLike '*Mirror https://dead.one did not answer: injected network failure'
        $warnings[1] | Should -BeLike '*Mirror https://dead.two did not answer: injected network failure'
    }

    It 'throws naming every mirror when none answers' {
        $script:Http.AddRoute('.', (New-DlFakeResponse -Fault))
        { InModuleScope DlScripts { Search-LibGen -Mirrors @('https://a.test', 'https://b.test') -Query 'x' } } |
            Should -Throw 'No Library Genesis mirror answered (tried: https://a.test, https://b.test)'
    }
}

Describe 'Save-LibGenFile' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Log = Join-Path $script:Root 'dl.log'
        InModuleScope DlScripts -Parameters @{ Path = $script:Log } { Set-DlLogOption -FilePath $Path }
        $script:Path = Join-Path $script:Root 'out/book.epub'
        $script:Good = [System.Text.Encoding]::ASCII.GetBytes('the real book')
        $script:Md5 = (Get-FileHash -InputStream ([System.IO.MemoryStream]::new($script:Good)) -Algorithm MD5).Hash.ToLowerInvariant()
        $script:Page = New-DlFakeResponse -Text "<a href=`"get.php?md5=$($script:Md5)&amp;key=K`">"
        $script:Http = Use-DlFakeHttp
        Mock -ModuleName DlScripts Wait-DlDelay { }
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'downloads from the ads link and returns the downloaded file' {
        $script:Http.AddRoute("^GET https://libgen\.la/ads\.php\?md5=$($script:Md5)\n", $script:Page)
        $script:Http.AddRoute("^GET https://libgen\.la/get\.php\?md5=$($script:Md5)&key=K\n", (New-DlFakeResponse -Bytes $script:Good))
        $file = InModuleScope DlScripts -Parameters @{ Md5 = $script:Md5; Path = $script:Path } { Save-LibGenFile -Md5 $Md5 -Mirrors @('https://libgen.la') -Path $Path }
        $file.Bytes | Should -Be $script:Good.Length
        [System.IO.File]::ReadAllBytes($script:Path) | Should -Be $script:Good
    }

    It 'deletes a file with the wrong hash and falls through to the next mirror' {
        $script:Http.AddRoute('/ads\.php', $script:Page)
        $script:Http.AddRoute('https://a\.test/get\.php', (New-DlFakeResponse -Text 'corrupt'))
        $script:Http.AddRoute('https://b\.test/get\.php', (New-DlFakeResponse -Bytes $script:Good))
        InModuleScope DlScripts -Parameters @{ Md5 = $script:Md5; Path = $script:Path } { Save-LibGenFile -Md5 $Md5 -Mirrors @('https://a.test', 'https://b.test') -Path $Path | Out-Null }
        [System.IO.File]::ReadAllBytes($script:Path) | Should -Be $script:Good
        $warnings = @(Get-Content -LiteralPath $script:Log | Where-Object { $_ -like '*`[WARN`]*' })
        $warnings.Count | Should -Be 1
        $warnings[0] | Should -BeLike '*Download via https://a.test failed: MD5 mismatch*'
    }

    It 'throws naming each failure when every mirror fails' {
        $script:Http.AddRoute('https://a\.test', (New-DlFakeResponse -Text '<html></html>'))
        $script:Http.AddRoute('https://b\.test', (New-DlFakeResponse -Status 503 -Text 'x'))
        $failure = try { InModuleScope DlScripts -Parameters @{ Md5 = $script:Md5; Path = $script:Path } { Save-LibGenFile -Md5 $Md5 -Mirrors @('https://a.test', 'https://b.test') -Path $Path }; $null } catch { $_.Exception.Message }
        $failure | Should -BeLike "Could not download $($script:Md5) from any mirror: https://a.test (no download link on the ads page); https://b.test (*returned 503*)"
        Test-Path -LiteralPath $script:Path | Should -BeFalse
    }
}
