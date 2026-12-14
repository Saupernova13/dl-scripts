BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $html = Get-DlFixture -Area libgen -Name 'search-gods-and-generals.html' -Raw
    $rows = InModuleScope DlScripts -Parameters @{ Html = $html } { ConvertFrom-LibGenSearchHtml -Html $Html }
    $script:Gods = @($rows | ForEach-Object { $_ })
    function script:Invoke-Book {
        param([hashtable]$Arguments = @{})
        $Arguments.Query = if ($Arguments.ContainsKey('Query')) { $Arguments.Query } else { 'gods and generals' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlBook @Arguments }
    }
    function script:Get-Items {
        return @((Invoke-Book @{ List = $true }).items)
    }
}

Describe 'Invoke-DlBook' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Books'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $script:Saved = @{ Md5s = @(); Mirrors = $null; Fail = @() }
        Mock -ModuleName DlScripts Search-LibGen { [pscustomobject]@{ Mirror = 'https://libgen.gl'; Books = $script:Gods } }
        Mock -ModuleName DlScripts Save-LibGenFile {
            $script:Saved.Md5s += $Md5
            $script:Saved.Mirrors = $Mirrors
            if ($script:Saved.Fail -contains $script:Saved.Md5s.Count) { throw 'mirrors down' }
            [pscustomobject]@{ Path = $Path; Bytes = 1; Resumed = $false }
        }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is registered as book, with its parameters documented' {
        $command = InModuleScope DlScripts { Get-DlCommand -Name 'book' }
        $command.Summary | Should -Be 'Books, novels and textbooks from Library Genesis'
        $help = InModuleScope DlScripts { Get-Help Invoke-DlBook -Full }
        foreach ($name in 'Query', 'Dest', 'List', 'Pick', 'MaxResults') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
    }

    It 'takes the query as the remaining arguments, from position 0' {
        $parameter = InModuleScope DlScripts { (Get-Command Invoke-DlBook).Parameters['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $parameter.Position | Should -Be 0
        $parameter.ValueFromRemainingArguments | Should -BeTrue
        $parameter.Mandatory | Should -BeTrue
    }

    It '--list returns numbered candidates and downloads nothing' {
        $result = Invoke-Book @{ List = $true }
        $result.status | Should -Be 'listed'
        $result.destination | Should -Be $script:Library
        $result.message | Should -Be 'N candidate(s). Download one with: dl book "gods and generals" --pick <n>'.Replace('N candidate(s)', "$(@($result.items).Count) candidate(s)")
        $first = $result.items[0]
        $first.index | Should -Be 1
        $first.kind | Should -Be 'novel'
        $first.format | Should -Be 'epub'
        $first.author | Should -Be 'Jeff Shaara'
        $first.path | Should -BeLike (Join-Path $script:Library 'Novels*Jeff Shaara*.epub')
        $first.label | Should -Be "[1] $($first.title) - Jeff Shaara ($($first.year)) epub $($first.size) [novel]"
        Should -Invoke -ModuleName DlScripts Save-LibGenFile -Times 0 -Exactly
    }

    It '--max-results caps the list and the default is 10' {
        @((Invoke-Book @{ List = $true; MaxResults = 2 }).items).Count | Should -Be 2
        @(Get-Items).Count | Should -BeLessOrEqual 10
    }

    It '--pick downloads only the chosen candidate' {
        $items = Get-Items
        $items.Count | Should -BeGreaterThan 1
        $candidateTwo = (InModuleScope DlScripts -Parameters @{ Books = $script:Gods } {
                Select-LibGenBook -Books $Books -Query 'gods and generals' -Language 'English' -NovelFormats @('epub', 'azw3', 'mobi', 'pdf') -TextbookFormats @('pdf', 'epub', 'djvu')
            })[1]
        $result = Invoke-Book @{ Pick = 2 }
        $result.status | Should -Be 'saved'
        $script:Saved.Md5s | Should -Be @($candidateTwo.Md5)
        $result.paths | Should -Be @($items[1].path)
    }

    It 'rejects --pick outside the shown range with a usage error naming the range' -TestCases @(
        @{ Pick = 0 }, @{ Pick = 3 }, @{ Pick = -1 }
    ) {
        $failure = try { Invoke-Book @{ Pick = $Pick; MaxResults = 2 }; $null } catch { $_.Exception }
        $failure.Message | Should -BeLike '--pick must be between 1 and 2*'
        InModuleScope DlScripts -Parameters @{ F = $failure } { Test-DlUsageError -Exception $F } | Should -BeTrue
        Should -Invoke -ModuleName DlScripts Save-LibGenFile -Times 0 -Exactly
    }

    It 'downloads the top candidate and returns the saved shape' {
        $items = Get-Items
        $result = Invoke-Book
        $result.status | Should -Be 'saved'
        $result.title | Should -Be $items[0].title
        $result.paths | Should -Be @($items[0].path)
        $result.author | Should -Be 'Jeff Shaara'
        $result.format | Should -Be 'epub'
        $result.kind | Should -Be 'novel'
        $result.destination | Should -Be $script:Library
        $script:Saved.Mirrors[0] | Should -Be 'https://libgen.gl'
        @($script:Saved.Mirrors).Count | Should -Be 5
        @($script:Saved.Mirrors | Select-Object -Unique).Count | Should -Be 5
    }

    It 'reports a book already in the library as upToDate, even under a differently written name' {
        $items = Get-Items
        $folder = Split-Path -Parent $items[0].path
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        $existing = Join-Path $folder (([System.IO.Path]::GetFileNameWithoutExtension($items[0].path) -replace ' - ', ' ') + '.epub')
        New-Item -ItemType File -Path $existing | Out-Null
        $result = Invoke-Book
        $result.status | Should -Be 'upToDate'
        $result.paths | Should -Be @($existing)
        Should -Invoke -ModuleName DlScripts Save-LibGenFile -Times 0 -Exactly
    }

    It 'falls back to the next candidate when a download fails' {
        $script:Saved.Fail = @(1)
        $items = Get-Items
        $result = Invoke-Book
        $result.status | Should -Be 'saved'
        $script:Saved.Md5s.Count | Should -Be 2
        $result.paths | Should -Be @($items[1].path)
    }

    It 'throws after trying three candidates when every one fails' {
        $script:Saved.Fail = @(1, 2, 3, 4)
        { Invoke-Book } | Should -Throw 'Download failed for every candidate tried*mirrors down*'
        $script:Saved.Md5s.Count | Should -Be 3
    }

    It 'returns notFound with the formats seen when rows exist but none is allowed' {
        $odd = @(1..3 | ForEach-Object { [pscustomobject]@{ Md5 = "$_"; Title = 'Gods and Generals'; Series = ''; Author = 'Shaara, Jeff'; Year = 1996; Language = 'English'; Ext = 'lit'; Size = '1 MB'; Collection = 'f' } })
        Mock -ModuleName DlScripts Search-LibGen { [pscustomobject]@{ Mirror = 'https://libgen.gl'; Books = $odd } }
        $result = Invoke-Book
        $result.status | Should -Be 'notFound'
        $result.message | Should -Be 'No match for gods and generals. Rows were found but none in an allowed format. Formats seen: lit'
    }

    It 'returns notFound for a nonsense query, and for a search with no rows' {
        (Invoke-Book @{ Query = 'zzqx plugh xyzzy' }).status | Should -Be 'notFound'
        Mock -ModuleName DlScripts Search-LibGen { [pscustomobject]@{ Mirror = 'https://libgen.gl'; Books = @() } }
        (Invoke-Book).message | Should -Be 'No match for gods and generals.'
    }

    It 'lets a search with no answering mirror through as an error' {
        Mock -ModuleName DlScripts Search-LibGen { throw 'No Library Genesis mirror answered (tried: a)' }
        { Invoke-Book } | Should -Throw '*No Library Genesis mirror answered*'
    }

    It 'refuses a dead drive before searching' {
        Mock -ModuleName DlScripts Resolve-DlDestination { throw "Destination drive 'Q:\' is not connected" }
        { Invoke-Book } | Should -Throw '*not connected*'
        Should -Invoke -ModuleName DlScripts Search-LibGen -Times 0 -Exactly
    }

    It 'registers its config defaults' {
        $config = InModuleScope DlScripts { Get-DlConfig -Section 'book' }
        $config.language | Should -Be 'English'
        $config.maxResults | Should -Be 10
        $config.searchPages | Should -Be 4
        @($config.mirrors).Count | Should -Be 5
        @($config.novelFormats) | Should -Be @('epub', 'azw3', 'mobi', 'pdf')
        @($config.textbookFormats) | Should -Be @('pdf', 'epub', 'djvu')
    }
}
