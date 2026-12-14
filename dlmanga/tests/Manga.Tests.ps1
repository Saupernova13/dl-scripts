# Offline tests for dlmanga: Weeb Central and nyaa parsing, decisions, file names, ComicInfo,
# the CBZ writer, the job record and the worker. Fixtures are captures of the real pages
# (the chapter list is trimmed to a few entries; "Chapter 100.5" and "Side Story" are hand-added).

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:Lib  = Join-Path (Split-Path -Parent $script:Root) 'lib'
    . (Join-Path $script:Lib 'Platform.ps1')
    . (Join-Path $script:Root 'Jobs.ps1')
    . (Join-Path $script:Root 'WeebCentral.ps1')
    . (Join-Path $script:Root 'Nyaa.ps1')
    function Write-Log { param([string]$Message, [string]$Level = 'INFO') }

    function Read-Fixture {
        param([string]$Name)
        return [System.IO.File]::ReadAllText((Join-Path (Join-Path $PSScriptRoot 'fixtures') $Name), [System.Text.Encoding]::UTF8)
    }
    $script:Chapters = @(ConvertFrom-WeebCentralChapterList (Read-Fixture 'wc-chapters.html'))
    $script:Series   = ConvertFrom-WeebCentralSeries -Html (Read-Fixture 'wc-series.html') -Id '01J76XYDMWWJX3T4BFWR84FQQK'
    function New-Ch { param([string]$Num, [string]$Label) [PSCustomObject]@{ Id = "id$Num"; Label = $Label; NumberText = $Num; IsSpecial = (-not $Num) } }
}

Describe 'Weeb Central search' {
    It 'parses the result link and title' {
        $r = @(ConvertFrom-WeebCentralSearch (Read-Fixture 'wc-search.html'))
        $r.Count | Should -Be 1
        $r[0].Id    | Should -Be '01J76XYDMWWJX3T4BFWR84FQQK'
        $r[0].Title | Should -Be 'Omniscient Reader'
        $r[0].Url   | Should -Be 'https://weebcentral.com/series/01J76XYDMWWJX3T4BFWR84FQQK'
    }
    It 'prefers the exact normalized title over an earlier partial hit' {
        $res = @(
            [PSCustomObject]@{ Id = 'A'; Title = "Omniscient Reader's Viewpoint Side Story" }
            [PSCustomObject]@{ Id = 'B'; Title = 'Omniscient Reader' })
        (Select-WeebCentralMatch -Results $res -Query 'omniscient-reader!').Id | Should -Be 'B'
    }
    It 'falls back to the first hit holding every query word, else nothing' {
        $res = @(
            [PSCustomObject]@{ Id = 'A'; Title = 'Reader Of Nothing' }
            [PSCustomObject]@{ Id = 'B'; Title = "Omniscient Reader's Viewpoint" })
        (Select-WeebCentralMatch -Results $res -Query 'Omniscient Reader').Id | Should -Be 'B'
        Select-WeebCentralMatch -Results $res -Query 'Berserk' | Should -BeNullOrEmpty
        Select-WeebCentralMatch -Results @() -Query 'Berserk' | Should -BeNullOrEmpty
    }
    It 'posts the query as the text form field' {
        Mock Get-WeebCentralPage { Read-Fixture 'wc-search.html' }
        (Find-WeebCentralSeries -Query 'omniscient reader').Id | Should -Be '01J76XYDMWWJX3T4BFWR84FQQK'
        Should -Invoke Get-WeebCentralPage -Times 1 -ParameterFilter { $Form.text -eq 'omniscient reader' -and $Url -like '*/search/simple?location=main' }
    }
}

Describe 'Weeb Central series page' {
    It 'reads the title, type, status, year and people' {
        $script:Series.Title   | Should -Be 'Omniscient Reader'
        $script:Series.Type    | Should -Be 'Manhwa'
        $script:Series.Status  | Should -Be 'Ongoing'
        $script:Series.Year    | Should -Be 2020
        $script:Series.Authors | Should -Be @('Sing-Shong', 'UMI')
        $script:Series.Tags    | Should -Contain 'Action'
        $script:Series.Url     | Should -Be 'https://weebcentral.com/series/01J76XYDMWWJX3T4BFWR84FQQK'
    }
    It 'reads the description as plain text' {
        $script:Series.Description | Should -Match '^Back then, Dok-Ja'
        $script:Series.Description | Should -Not -Match '<'
    }
}

Describe 'Weeb Central chapter list' {
    It 'returns ascending order with numbers, decimals and specials' {
        $script:Chapters.Count | Should -Be 7
        @($script:Chapters.Label) | Should -Be @('Chapter 0', 'Chapter 1', 'Side Story', 'Chapter 100.5', 'Chapter 317', 'Chapter 318', 'Chapter 319')
        $script:Chapters[0].Number | Should -Be 0
        $script:Chapters[0].IsSpecial | Should -BeFalse
        $script:Chapters[2].IsSpecial | Should -BeTrue
        $script:Chapters[3].NumberText | Should -Be '100.5'
        $script:Chapters[6].Id | Should -Be '01M9EPRMQBR1023V9R6Y57RMF4'
    }
    It 'accepts the Chapter/Episode/Ch./Ep. label styles' {
        $html = '<a href="/chapters/AAA1"> <span class="">Ep. 12</span></a><a href="/chapters/BBB2"> <span class="">Episode 3.5</span></a><a href="/chapters/CCC3"> <span class="">Chapter 7 - Extra</span></a>'
        $c = @(ConvertFrom-WeebCentralChapterList $html)
        @($c | Where-Object { -not $_.IsSpecial }).Count | Should -Be 2
        ($c | Where-Object Id -eq 'BBB2').NumberText | Should -Be '3.5'
        ($c | Where-Object Id -eq 'CCC3').IsSpecial | Should -BeTrue
    }
    It 'applies --from and --to to numbered chapters only' {
        @((Select-MangaChapters -Chapters $script:Chapters -From 100 -To 318).Label) | Should -Be @('Chapter 100.5', 'Chapter 317', 'Chapter 318')
        @((Select-MangaChapters -Chapters $script:Chapters -From 318).Label)         | Should -Be @('Chapter 318', 'Chapter 319')
        @((Select-MangaChapters -Chapters $script:Chapters -To 1).Label)             | Should -Be @('Chapter 0', 'Chapter 1')
    }
    It 'keeps specials when no range is given' {
        @(Select-MangaChapters -Chapters $script:Chapters).Count | Should -Be 7
    }
}

Describe 'Weeb Central page images' {
    It 'extracts the page urls in order' {
        $u = @(ConvertFrom-WeebCentralImages (Read-Fixture 'wc-images.html'))
        $u.Count | Should -Be 20
        $u[0]  | Should -Be 'https://scans.lastation.us/manga/Omniscient-Readers-Viewpoint/0319-001.png'
        $u[19] | Should -Be 'https://scans.lastation.us/manga/Omniscient-Readers-Viewpoint/0319-020.png'
    }
    It 'ignores relative and non-image sources and drops duplicates' {
        $html = '<img src="/static/images/broken_image.jpg"><img src="https://x.test/a.jpg"><img src="https://x.test/a.jpg"><img src="https://x.test/page"><img src="https://x.test/b.webp?v=1">'
        @(ConvertFrom-WeebCentralImages $html) | Should -Be @('https://x.test/a.jpg', 'https://x.test/b.webp?v=1')
    }
}

Describe 'file names' {
    It 'zero-pads the integer part and keeps decimals' {
        Format-MangaChapterNumber '1'     | Should -Be '001'
        Format-MangaChapterNumber '10.5'  | Should -Be '010.5'
        Format-MangaChapterNumber '319'   | Should -Be '319'
        Format-MangaChapterNumber '1200'  | Should -Be '1200'
    }
    It 'names numbered chapters and files specials under Specials' {
        $d = Join-Path $TestDrive 'Omniscient Reader'
        Get-MangaChapterPath -Dir $d -Series 'Omniscient Reader' -Chapter (New-Ch '1' 'Chapter 1') |
            Should -Be (Join-Path $d 'Omniscient Reader Ch.001.cbz')
        Get-MangaChapterPath -Dir $d -Series 'Omniscient Reader' -Chapter (New-Ch '100.5' 'Chapter 100.5') |
            Should -Be (Join-Path $d 'Omniscient Reader Ch.100.5.cbz')
        Get-MangaChapterPath -Dir $d -Series 'Omniscient Reader' -Chapter (New-Ch '' 'Side: Story?') |
            Should -Be (Join-Path (Join-Path $d 'Specials') 'Omniscient Reader - Side Story.cbz')
    }
}

Describe 'ComicInfo.xml' {
    It 'carries the series metadata and is well-formed' {
        $x = [xml](New-MangaComicInfo -Series $script:Series -Chapter (New-Ch '319' 'Chapter 319') -Shelf 'Webtoons' -PageCount 20)
        $ci = $x.ComicInfo
        $ci.Series | Should -Be 'Omniscient Reader'
        $ci.Number | Should -Be '319'
        $ci.Title  | Should -Be 'Chapter 319'
        $ci.Writer | Should -Be 'Sing-Shong, UMI'
        $ci.Genre  | Should -Match 'Action'
        $ci.Year   | Should -Be '2020'
        $ci.LanguageISO | Should -Be 'en'
        $ci.Manga  | Should -Be 'No'
        $ci.Web    | Should -Be 'https://weebcentral.com/series/01J76XYDMWWJX3T4BFWR84FQQK'
        $ci.PageCount | Should -Be '20'
    }
    It 'reads right to left on the Manga shelf and omits Number for specials' {
        $x = [xml](New-MangaComicInfo -Series $script:Series -Chapter (New-Ch '' 'Side Story') -Shelf 'Manga' -PageCount 3)
        $x.ComicInfo.Manga | Should -Be 'YesAndRightToLeft'
        $x.ComicInfo.SelectSingleNode('Number') | Should -BeNullOrEmpty
    }
    It 'escapes markup in the summary' {
        $s = $script:Series.PSObject.Copy()
        $s.Description = 'Fish & Chips <b>"quoted"</b>'
        $xml = New-MangaComicInfo -Series $s -Chapter (New-Ch '1' 'Chapter 1') -Shelf 'Manga' -PageCount 1
        $xml | Should -Match 'Fish &amp; Chips &lt;b&gt;'
        ([xml]$xml).ComicInfo.Summary | Should -Be 'Fish & Chips <b>"quoted"</b>'
    }
}

Describe 'Write-MangaCbz' {
    It 'writes ComicInfo.xml first, then the pages in order, and leaves no .part' {
        $path = Join-Path $TestDrive 'out/Series Ch.001.cbz'
        $pages = @(
            [PSCustomObject]@{ Name = '001.png'; Bytes = [byte[]](1, 2, 3) }
            [PSCustomObject]@{ Name = '002.jpg'; Bytes = [byte[]](4, 5) }
            [PSCustomObject]@{ Name = '003.webp'; Bytes = [byte[]](6) })
        Write-MangaCbz -Path $path -ComicInfo '<ComicInfo/>' -Pages $pages
        Test-Path -LiteralPath "$path.part" | Should -BeFalse
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($path)
        try {
            @($zip.Entries.FullName) | Should -Be @('ComicInfo.xml', '001.png', '002.jpg', '003.webp')
            $e = $zip.Entries[1]
            $e.CompressedLength | Should -BeLessOrEqual ($e.Length + 16)   # stored, not deflated
            $ms = New-Object System.IO.MemoryStream
            $st = $e.Open(); $st.CopyTo($ms); $st.Dispose()
            @($ms.ToArray()) | Should -Be @(1, 2, 3)
        } finally { $zip.Dispose() }
    }
    It 'removes the .part and writes nothing when a page cannot be written' {
        $path = Join-Path $TestDrive 'bad/Series Ch.002.cbz'
        { Write-MangaCbz -Path $path -ComicInfo '<ComicInfo/>' -Pages @([PSCustomObject]@{ Name = '001.png'; Bytes = $null }) } | Should -Throw
        Test-Path -LiteralPath "$path.part" | Should -BeFalse
        Test-Path -LiteralPath $path | Should -BeFalse
    }
}

Describe 'nyaa search' {
    BeforeAll { $script:Rows = @(ConvertFrom-NyaaSearch (Read-Fixture 'nyaa-search.html')) }
    It 'parses id, title, magnet, seeders, leechers and size' {
        $script:Rows.Count | Should -Be 7
        $r = $script:Rows | Where-Object Id -eq '1886021'
        $r.Title    | Should -Be '[Unpaid Ferryman] Overlord (Manga) (2016-2024) (Digital) (danke-Empire, Ushi, Kaos)'
        $r.Seeders  | Should -Be 30
        $r.Leechers | Should -Be 2
        $r.Size     | Should -Match 'MiB|GiB'
        $r.Magnet   | Should -Match '^magnet:\?xt=urn:btih:[0-9a-f]+&dn='
    }
    It 'rejects novels and audiobooks, keeps manga' {
        $keep = @($script:Rows | Where-Object { Test-NyaaTitleRelevant -Title $_.Title -Query 'overlord' })
        @($keep.Id | Sort-Object) | Should -Be @('1590403', '1672476', '1694456', '1886021', '2055077')
        Test-NyaaTitleRelevant -Title 'Overlord - Vol 16 (Audiobook) [Troglodyte]' -Query 'overlord' | Should -BeFalse
        Test-NyaaTitleRelevant -Title 'Overlord LN Vols 01-12 [EPUB]' -Query 'overlord' | Should -BeFalse
    }
    It 'needs every query word in the title' {
        Test-NyaaTitleRelevant -Title 'Overlord v01-16 [Yen Press]' -Query 'overlord manga' | Should -BeFalse
        Test-NyaaTitleRelevant -Title 'Overlord (Manga) Vol.18' -Query 'overlord manga' | Should -BeTrue
    }
    It 'scores a digital volume-range pack above a popular single volume' {
        $pack   = Get-NyaaScore -Title 'Overlord v01-13 (2019-2025) (Digital) (Ushi)' -Seeders 3
        $single = Get-NyaaScore -Title 'Overlord (Manga) Vol.18' -Seeders 400
        $pack | Should -Be 1203
        $single | Should -Be 400
        Get-NyaaScore -Title 'Berserk Complete' -Seeders 1 | Should -Be 1001
        Get-NyaaScore -Title 'Overlord (Manga) Vol.16 - Vol.17' -Seeders 4 | Should -Be 1004
    }
}

Describe 'nyaa file lists' {
    It 'accepts a pack of cbz files' {
        $f = @(ConvertFrom-NyaaFileList (Read-Fixture 'nyaa-view-manga.html'))
        $f.Count | Should -Be 19
        Test-NyaaComicFiles $f | Should -BeTrue
    }
    It 'rejects an epub light novel pack' {
        $f = @(ConvertFrom-NyaaFileList (Read-Fixture 'nyaa-view-novel.html'))
        $f.Count | Should -Be 36
        Test-NyaaComicFiles $f | Should -BeFalse
    }
    It 'rejects a pdf or audio pack and an empty list' {
        Test-NyaaComicFiles @('a.pdf', 'b.pdf', 'c.jpg') | Should -BeFalse
        Test-NyaaComicFiles @('a.m4b', 'b.mp3') | Should -BeFalse
        Test-NyaaComicFiles @() | Should -BeFalse
    }
    It 'accepts loose page images' {
        Test-NyaaComicFiles @('001.jpg', '002.jpg', '003.png') | Should -BeTrue
    }
}

Describe 'Get-NyaaCandidates and Select-NyaaPick' {
    BeforeAll {
        Mock Get-NyaaPage { Read-Fixture 'nyaa-search.html' } -ParameterFilter { $Url -like '*/?f=0&c=3_1&q=*' }
        Mock Get-NyaaPage { Read-Fixture 'nyaa-view-manga.html' } -ParameterFilter { $Url -like '*/view/*' }
        Mock Get-NyaaPage { Read-Fixture 'nyaa-view-novel.html' } -ParameterFilter { $Url -like '*/view/1694456' }
    }
    It 'verifies only the top three and skips the failed one' {
        $c = @(Get-NyaaCandidates -Query 'overlord')
        @($c.Id) | Should -Be @('2055077', '1694456', '1590403', '1886021', '1672476')
        @($c.Verified) | Should -Be @($true, $false, $true, $null, $null)
        Should -Invoke Get-NyaaPage -Times 4 -Exactly
        (Select-NyaaPick -Candidates $c -MinSeeds 5).Id | Should -Be '2055077'
        (Select-NyaaPick -Candidates $c -MinSeeds 50)   | Should -BeNullOrEmpty
        (Select-NyaaPick -Candidates $c -MinSeeds 1).Id | Should -Be '2055077'
    }
    It 'asks nyaa for the English-translated literature category sorted by seeders' {
        Get-NyaaCandidates -Query 'berserk & co' | Out-Null
        Should -Invoke Get-NyaaPage -ParameterFilter { $Url -eq 'https://nyaa.si/?f=0&c=3_1&q=berserk%20%26%20co&s=seeders&o=desc' }
    }
}

Describe 'decisions' {
    It 'picks the shelf: override, then type, then Manga' {
        Get-MangaShelf -Series $script:Series | Should -Be 'Manhwa'
        Get-MangaShelf -Series ([PSCustomObject]@{ Type = 'Manga' }) | Should -Be 'Manga'
        Get-MangaShelf -Series ([PSCustomObject]@{ Type = 'Manhua' }) | Should -Be 'Webtoons'
        Get-MangaShelf -Series $null | Should -Be 'Manga'
        Get-MangaShelf -Override 'manga' -Series $script:Series | Should -Be 'Manga'
        Get-MangaShelf -Override 'WEBTOONS' -Series ([PSCustomObject]@{ Type = 'Manga' }) | Should -Be 'Webtoons'
        Get-MangaShelf -Override 'manhwa' -Series ([PSCustomObject]@{ Type = 'Manga' }) | Should -Be 'Manhwa'
        Get-MangaShelf -Series ([PSCustomObject]@{ Type = 'OEL' }) | Should -Be 'Webtoons'
    }
    It 'decides the mode' -ForEach @(
        @{ fc = $true;  fv = $false; shelf = 'Manga';    wc = $true;  ny = $true;  want = 'chapters' }
        @{ fc = $true;  fv = $false; shelf = 'Manga';    wc = $false; ny = $true;  want = 'need-weebcentral' }
        @{ fc = $false; fv = $true;  shelf = 'Webtoons'; wc = $true;  ny = $true;  want = 'torrent' }
        @{ fc = $false; fv = $true;  shelf = 'Manga';    wc = $true;  ny = $false; want = 'need-nyaa' }
        @{ fc = $false; fv = $false; shelf = 'Webtoons'; wc = $true;  ny = $true;  want = 'chapters' }
        @{ fc = $false; fv = $false; shelf = 'Manhwa';   wc = $true;  ny = $true;  want = 'chapters' }
        @{ fc = $false; fv = $false; shelf = 'Webtoons'; wc = $false; ny = $true;  want = 'torrent' }
        @{ fc = $false; fv = $false; shelf = 'Manga';    wc = $true;  ny = $true;  want = 'torrent' }
        @{ fc = $false; fv = $false; shelf = 'Manga';    wc = $true;  ny = $false; want = 'chapters' }
        @{ fc = $false; fv = $false; shelf = 'Manga';    wc = $false; ny = $false; want = 'none' }
    ) {
        Get-MangaMode -ForceChapters:$fc -ForceVolumes:$fv -Shelf $shelf -HasWeebCentral $wc -HasNyaa $ny | Should -Be $want
    }
}

Describe 'job record' {
    BeforeAll { Mock Get-DlDataRoot { $TestDrive } }
    It 'carries every field the watchdog reads' {
        $job = New-DlmangaJob -Title 'Omniscient Reader' -SeriesName 'Omniscient Reader' -Shelf 'Webtoons' `
                -Destination (Join-Path $TestDrive 'dest') -Series $script:Series -Chapters $script:Chapters
        foreach ($f in 'id', 'status', 'title', 'message', 'pid', 'createdAt', 'startedAt', 'lastUpdate', 'completedAt', 'jobFile', 'logFile') {
            $job.PSObject.Properties.Name | Should -Contain $f
        }
        $job.status | Should -Be 'pending'
        $job.total  | Should -Be 7
        $job.createdAt | Should -Match '^\d{4}-\d\d-\d\dT.*Z$'
        $job.jobFile | Should -Be (Join-Path (Join-Path (Join-Path $TestDrive 'dlmanga') 'jobs') "$($job.id).json")
        $job.logFile | Should -Be ([System.IO.Path]::ChangeExtension($job.jobFile, '.log'))
    }
    It 'round-trips through the job file' {
        $job = New-DlmangaJob -Title 'T' -SeriesName 'T' -Shelf 'Manga' -Destination 'D' -Series $script:Series -Chapters $script:Chapters
        Save-DlmangaJob -Job $job -Strict
        $back = Read-DlmangaJob $job.id
        $back.id | Should -Be $job.id
        @($back.chapters).Count | Should -Be 7
        $back.series.Title | Should -Be 'Omniscient Reader'
    }
    It 'reports a dead worker pid on an active job as orphaned' {
        $job = [PSCustomObject]@{ status = 'running'; pid = 2147483000 }
        Resolve-DlmangaJobStatus $job | Should -Be 'orphaned'
        Resolve-DlmangaJobStatus ([PSCustomObject]@{ status = 'completed'; pid = 2147483000 }) | Should -Be 'completed'
        Resolve-DlmangaJobStatus ([PSCustomObject]@{ status = 'running'; pid = $PID }) | Should -Be 'running'
    }
    It 'fails a job only when nothing is on disk and something failed' {
        $j = New-DlmangaJob -Title 'T' -SeriesName 'T' -Shelf 'Manga' -Destination 'D' -Series $script:Series -Chapters @()
        $j.failed = @('Chapter 1')
        Complete-DlmangaJob -Job $j
        $j.status | Should -Be 'failed'
        $j.done = 1
        Complete-DlmangaJob -Job $j
        $j.status | Should -Be 'completed'
        $j.completedAt | Should -Not -BeNullOrEmpty
    }
}

Describe 'Invoke-DlmangaWorker' {
    BeforeAll {
        Mock Get-DlDataRoot { $TestDrive }
        # Later mocks win, so the specific ones come last.
        Mock Get-WeebCentralPage { Read-Fixture 'wc-images.html' }
        Mock Get-WeebCentralPage { '<img src="https://x.test/bad.png">' } -ParameterFilter { $Url -like '*/chapters/idbad/images*' }
        Mock Get-MangaImageBytes { , ([byte[]](1, 2, 3, 4)) }
        Mock Get-MangaImageBytes { $null } -ParameterFilter { $Url -like '*bad.png' }
    }
    It 'skips existing chapters, records failures, writes specials and updates the job' {
        $dest = Join-Path $TestDrive 'Omniscient Reader'
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        $existing = Join-Path $dest 'Omniscient Reader Ch.001.cbz'
        [System.IO.File]::WriteAllBytes($existing, [byte[]](9, 9, 9))

        $chapters = @((New-Ch '1' 'Chapter 1'), (New-Ch '2' 'Chapter 2'), (New-Ch '3' 'Chapter 3'), (New-Ch '' 'Side Story'))
        $chapters[1].Id = 'idbad'
        $job = New-DlmangaJob -Title 'Omniscient Reader' -SeriesName 'Omniscient Reader' -Shelf 'Webtoons' `
                -Destination $dest -Series $script:Series -Chapters $chapters -DelayMs 0
        Save-DlmangaJob -Job $job -Strict
        $job = Read-DlmangaJob $job.id      # the worker gets the job back from disk

        Invoke-DlmangaWorker -Job $job

        [System.IO.File]::ReadAllBytes($existing).Length | Should -Be 3
        Test-Path -LiteralPath (Join-Path $dest 'Omniscient Reader Ch.003.cbz') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $dest 'Omniscient Reader Ch.002.cbz') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path (Join-Path $dest 'Specials') 'Omniscient Reader - Side Story.cbz') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $dest -Recurse -Filter '*.part').Count | Should -Be 0

        $saved = Read-DlmangaJob $job.id
        $saved.status | Should -Be 'completed'
        $saved.done   | Should -Be 3
        $saved.saved  | Should -Be 2
        @($saved.failed) | Should -Be @('Chapter 2')
        $saved.pid    | Should -Be $PID
        $saved.startedAt   | Should -Not -BeNullOrEmpty
        $saved.lastUpdate  | Should -Not -BeNullOrEmpty
        $saved.completedAt | Should -Not -BeNullOrEmpty
        $saved.doneBytes   | Should -BeGreaterThan 0
        Should -Invoke Get-MangaImageBytes -ParameterFilter { $Url -like '*0319-001.png' } -Times 2 -Exactly
    }
    It 'resumes: a second run over the same job file downloads nothing new' {
        $jobFile = Get-ChildItem -LiteralPath (Join-Path (Join-Path $TestDrive 'dlmanga') 'jobs') -Filter '*.json' | Select-Object -First 1
        $job = Read-DlmangaJobFile $jobFile.FullName
        $job.chapters = @($job.chapters | Where-Object { $_.id -ne 'idbad' })
        $job.total = @($job.chapters).Count
        Invoke-DlmangaWorker -Job $job
        $job.done | Should -Be 3
        $job.saved | Should -Be 0
        $job.status | Should -Be 'completed'
    }
}
