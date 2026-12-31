# dl book end to end: the LibGen client, ranking, filing and download (MD5 check included) are real; the mirrors are
# the fake HTTP handler, serving the client tests' search capture.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Page { param([string]$Name) Get-DlFixture -Area libgen -Name "search-$Name.html" -Raw }
    function script:Get-Md5 {
        param([byte[]]$Bytes)
        ([System.BitConverter]::ToString([System.Security.Cryptography.MD5]::Create().ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant()
    }
    # The mirrors answer a search with -Page. Each book's MD5 is rewritten to that of the small file served for it, so a
    # download passes the check; -Fail: the files of these books are missing. -Dead: these mirrors answer no search.
    function script:Set-LibGen {
        param([string]$Page = (Get-Page 'gods-and-generals'), [string[]]$Fail = @(), [string[]]$Dead = @())
        $script:Http = Use-DlFakeHttp
        $script:Md5 = @{}
        foreach ($old in @([regex]::Matches($Page, '/ads\.php\?md5=([0-9a-fA-F]{32})') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)) {
            $bytes = [System.Text.Encoding]::ASCII.GetBytes($old.ToLowerInvariant())
            $new = Get-Md5 $bytes
            $script:Md5[$old.ToLowerInvariant()] = $new
            $Page = $Page -replace $old, $new
            $script:Http.AddRoute("/ads\.php\?md5=$new", (New-DlFakeResponse -Text "<a href=`"get.php?md5=$new&key=K`">GET</a>"))
            $status = if ($Fail -contains $old) { 404 } else { 200 }
            $script:Http.AddRoute("/get\.php\?md5=$new", (New-DlFakeResponse -Bytes $bytes -Status $status))
        }
        foreach ($mirror in $Dead) { $script:Http.AddRoute("^GET https://$([regex]::Escape($mirror))/", (New-DlFakeResponse -Status 404)) }
        $script:Http.AddRoute('index\.php.*&page=', (New-DlFakeResponse -Text (Get-Page 'empty')))
        $script:Http.AddRoute('index\.php', (New-DlFakeResponse -Text $Page))
    }
    function script:Get-Asked { param([string]$Match) @($script:Http.GetRequests() | ForEach-Object { [string]$_.Uri } | Where-Object { $_ -match $Match }) }
    function script:Invoke-Book {
        param([hashtable]$Arguments = @{})
        $Arguments.Query = if ($Arguments.ContainsKey('Query')) { $Arguments.Query } else { 'gods and generals' }
        if (-not $Arguments.ContainsKey('Dest')) { $Arguments.Dest = $script:Library }
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlBook @Arguments }
    }
    function script:Get-Items {
        return @((Invoke-Book @{ List = $true }).items)
    }
    $script:Rows = @(InModuleScope DlScripts -Parameters @{ Html = (Get-Page 'gods-and-generals') } { ConvertFrom-LibGenSearchHtml -Html $Html })
    # The original MD5s in ranking order.
    $script:Ranked = @(InModuleScope DlScripts -Parameters @{ Books = $script:Rows } {
            Select-LibGenBook -Books $Books -Query 'gods and generals' -Language 'English' -NovelFormats @('epub', 'azw3', 'mobi', 'pdf') -TextbookFormats @('pdf', 'epub', 'djvu')
        } | ForEach-Object { $_.Md5 })
}

Describe 'Invoke-DlBook' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Books'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-DlTestConfig @{ destinations = @{ book = $script:Library } }
        InModuleScope DlScripts { Resolve-DlDestination -Media book } | Should -BeLike "$($script:Root)*"
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Set-LibGen
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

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
        @(Get-Asked '/ads\.php|/get\.php').Count | Should -Be 0
        Test-Path -LiteralPath $script:Library | Should -BeFalse
    }

    It '--max-results caps the list and the default is 10' {
        @((Invoke-Book @{ List = $true; MaxResults = 2 }).items).Count | Should -Be 2
        @(Get-Items).Count | Should -BeLessOrEqual 10
    }

    It '--pick downloads only the chosen candidate' {
        $items = Get-Items
        $items.Count | Should -BeGreaterThan 1
        $result = Invoke-Book @{ Pick = 2 }
        $result.status | Should -Be 'saved'
        @(Get-Asked '/get\.php') | Should -Be @("https://libgen.la/get.php?md5=$($script:Md5[$script:Ranked[1]])&key=K")
        $result.paths | Should -Be @($items[1].path)
        Get-Content -LiteralPath $items[1].path -Raw | Should -Be $script:Ranked[1]
    }

    It 'rejects --pick outside the shown range with a usage error naming the range' -TestCases @(
        @{ Pick = 0 }, @{ Pick = 3 }, @{ Pick = -1 }
    ) {
        $failure = try { Invoke-Book @{ Pick = $Pick; MaxResults = 2 }; $null } catch { $_.Exception }
        $failure.Message | Should -BeLike '--pick must be between 1 and 2*'
        InModuleScope DlScripts -Parameters @{ F = $failure } { Test-DlUsageError -Exception $F } | Should -BeTrue
        @(Get-Asked '/get\.php').Count | Should -Be 0
    }

    It 'downloads the top candidate and returns the saved shape' {
        Set-LibGen -Dead 'libgen.la', 'libgen.li'
        $items = Get-Items
        $result = Invoke-Book
        $result.status | Should -Be 'saved'
        $result.title | Should -Be $items[0].title
        $result.paths | Should -Be @($items[0].path)
        $result.author | Should -Be 'Jeff Shaara'
        $result.format | Should -Be 'epub'
        $result.kind | Should -Be 'novel'
        $result.destination | Should -Be $script:Library
        Test-Path -LiteralPath $items[0].path | Should -BeTrue
        @(Get-Asked '/get\.php')[0] | Should -BeLike 'https://libgen.gl/*'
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
        @(Get-Asked '/get\.php').Count | Should -Be 0
    }

    It 'falls back to the next candidate when a download fails on every mirror, the one that answered the search first' {
        Set-LibGen -Fail $script:Ranked[0] -Dead 'libgen.la', 'libgen.li'
        $items = Get-Items
        $result = Invoke-Book
        $result.status | Should -Be 'saved'
        $result.paths | Should -Be @($items[1].path)
        $first = @(Get-Asked "/ads\.php\?md5=$($script:Md5[$script:Ranked[0]])" | ForEach-Object { ([uri]$_).Host })
        $first | Should -Be @('libgen.gl', 'libgen.la', 'libgen.li', 'libgen.bz', 'libgen.vg')
    }

    It 'throws after trying three candidates when every one fails' {
        Set-LibGen -Fail $script:Ranked
        { Invoke-Book } | Should -Throw 'Download failed for every candidate tried*404*'
        @(Get-Asked '/get\.php' | ForEach-Object { [regex]::Match($_, 'md5=(\w+)').Groups[1].Value } | Select-Object -Unique).Count | Should -Be 3
    }

    It 'returns notFound with the formats seen when rows exist but none is allowed' {
        Set-DlTestConfig @{ destinations = @{ book = $script:Library }; book = @{ novelFormats = @('lit'); textbookFormats = @('lit') } }
        $result = Invoke-Book
        $result.status | Should -Be 'notFound'
        $formats = @($script:Rows | ForEach-Object { $_.Ext } | Sort-Object -Unique) -join ', '
        $result.message | Should -Be "No match for gods and generals. Rows were found but none in an allowed format. Formats seen: $formats"
    }

    It 'returns notFound for a nonsense query, and for a search with no rows' {
        (Invoke-Book @{ Query = 'zzqx plugh xyzzy' }).status | Should -Be 'notFound'
        Set-LibGen -Page (Get-Page 'empty')
        (Invoke-Book).message | Should -Be 'No match for gods and generals.'
    }

    It 'lets a search with no answering mirror through as an error' {
        Set-LibGen -Dead 'libgen.la', 'libgen.li', 'libgen.gl', 'libgen.bz', 'libgen.vg'
        { Invoke-Book } | Should -Throw '*No Library Genesis mirror answered*'
    }

    It 'refuses a dead drive before searching' {
        $letter = [char[]]'QRSTUVWXYZ' | Where-Object { -not (Test-Path -LiteralPath "${_}:\") } | Select-Object -First 1
        { Invoke-Book @{ Dest = "${letter}:\Books" } } | Should -Throw '*not connected*'
        @($script:Http.GetRequests()).Count | Should -Be 0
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
