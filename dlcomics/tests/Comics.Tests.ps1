# Offline tests for dlcomics: GetComics search and post parsing, series-name matching and
# scoring, the download chain, resumable streaming, zip handling, the job record and the
# worker. Fixtures are captures of the real pages with scripts and ads stripped.

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:Lib  = Join-Path (Split-Path -Parent $script:Root) 'lib'
    . (Join-Path $script:Lib 'Platform.ps1')
    . (Join-Path $script:Root 'Jobs.ps1')
    . (Join-Path $script:Root 'GetComics.ps1')
    function Write-Log { param([string]$Message, [string]$Level = 'INFO') }

    function Read-Fixture {
        param([string]$Name)
        return [System.IO.File]::ReadAllText((Join-Path (Join-Path $PSScriptRoot 'fixtures') $Name), [System.Text.Encoding]::UTF8)
    }
    function New-Stream { param([byte[]]$Bytes) , (New-Object System.IO.MemoryStream (, $Bytes)) }
    function New-Dl { param([int]$Status, [long]$Total, [byte[]]$Bytes) [PSCustomObject]@{ Status = $Status; Total = $Total; Stream = (New-Stream $Bytes); Response = $null } }

    $script:HushP1 = @(ConvertFrom-GetComicsSearch (Read-Fixture 'search-batman-hush-p1.html'))
    $script:HushP2 = @(ConvertFrom-GetComicsSearch (Read-Fixture 'search-batman-hush-p2.html'))
    $script:Hush   = $script:HushP1 + $script:HushP2
    $script:Watchmen = @(ConvertFrom-GetComicsSearch (Read-Fixture 'search-watchmen-p1.html'))
    $script:Zip = Add-Type -AssemblyName System.IO.Compression.FileSystem -PassThru
}

Describe 'GetComics search' {
    It 'parses the result links and decodes the titles, dashes as " - "' {
        $script:HushP1.Count | Should -Be 12
        $script:HushP2.Count | Should -Be 7
        $script:HushP1[0].Title | Should -Be 'Batman - Hush #23 - 29 (2024)'
        $script:HushP1[0].Url   | Should -Be 'https://getcomics.org/dc/batman-hush-23-29-2024/'
    }
    It 'detects a next page only when it is linked' {
        Test-GetComicsNextPage -Html (Read-Fixture 'search-batman-hush-p1.html') -Page 1 | Should -BeTrue
        Test-GetComicsNextPage -Html (Read-Fixture 'search-batman-hush-p2.html') -Page 2 | Should -BeFalse
    }
    It 'follows the pages and stops when there is no next one' {
        Mock Get-GetComicsPage { Read-Fixture 'search-batman-hush-p1.html' }
        Mock Get-GetComicsPage { Read-Fixture 'search-batman-hush-p2.html' } -ParameterFilter { $Url -like '*/page/2/?s=batman+hush' }
        @(Find-GetComicsResults -Query 'batman hush').Count | Should -Be 19
        Should -Invoke Get-GetComicsPage -Times 2 -Exactly
        Should -Invoke Get-GetComicsPage -Times 1 -Exactly -ParameterFilter { $Url -eq 'https://getcomics.org/?s=batman+hush' }
    }
}

Describe 'series name' {
    It '<t> -> <s>' -ForEach @(
        @{ t = 'Batman - Hush #23 - 29 (2024)'; s = 'Batman - Hush' }
        @{ t = 'Watchmen (Collection) (1986-2019)'; s = 'Watchmen' }
        @{ t = 'Saga Vol. 12 (TPB) (2025)'; s = 'Saga' }
        @{ t = 'Saga of the Swamp Thing Book 1 - 4 (TPB) (2009-2011)'; s = 'Saga of the Swamp Thing' }
        @{ t = 'Batman - The Complete Hush (2005)'; s = 'Batman - The Complete Hush' }
        @{ t = 'The Elektra Saga #1 - 4 (1984)'; s = 'The Elektra Saga' }
        @{ t = 'Invincible Universe - Battle Beast Vol. 2 - The Emissary (TPB) (2026)'; s = 'Invincible Universe - Battle Beast' }
    ) {
        Get-ComicSeriesName $t | Should -Be $s
    }
    It 'makes a Windows-safe folder name' {
        ConvertTo-ComicFolderName 'Batman: Year One?' | Should -Be 'Batman - Year One'
    }
}

Describe 'scoring and picking' {
    It 'picks the collection for "watchmen"' {
        @(Select-ComicCandidates -Results $script:Watchmen -Query 'watchmen')[0].Title | Should -Be 'Watchmen (Collection) (1986-2019)'
    }
    It 'picks the exact series with a range for "batman hush"' {
        $r = @(Select-ComicCandidates -Results $script:Hush -Query 'batman hush')
        $r[0].Title | Should -Be 'Batman - Hush #23 - 29 (2024)'
        $r[0].Score | Should -Be 150
    }
    It 'keeps only results holding every query word' {
        $res = @(
            [PSCustomObject]@{ Title = 'Batman - Hush (2019)'; Url = 'a' }
            [PSCustomObject]@{ Title = 'Hush Money (2010)'; Url = 'b' })
        @(Select-ComicCandidates -Results $res -Query 'batman hush').Url | Should -Be @('a')
        @(Select-ComicCandidates -Results $res -Query 'nothing here').Count | Should -Be 0
    }
    It 'ranks a Fan-Made post last, and ties go to the earlier result' {
        $res = @(
            [PSCustomObject]@{ Title = 'Saga Fan-Made Collection (2020)'; Url = 'fan' }
            [PSCustomObject]@{ Title = 'Saga (2012)'; Url = 'first' }
            [PSCustomObject]@{ Title = 'Saga (2013)'; Url = 'second' })
        $r = @(Select-ComicCandidates -Results $res -Query 'saga')
        @($r.Url) | Should -Be @('first', 'second', 'fan')
        $r[2].Score | Should -Be -150
    }
    It '--all takes the pick''s series only, oldest first' {
        $g = @(Select-ComicSeriesPosts -Results $script:Hush -Series 'Batman - Hush')
        $g.Count | Should -BeGreaterThan 8
        $g[-1].Title | Should -Be 'Batman - Hush #23 - 29 (2024)'
        @($g | Where-Object { (Get-ComicSeriesName $_.Title) -ne 'Batman - Hush' }).Count | Should -Be 0
        $idx = @($g | ForEach-Object { $u = $_.Url; [array]::IndexOf(@($script:Hush.Url), $u) })
        for ($i = 1; $i -lt $idx.Count; $i++) { $idx[$i] | Should -BeLessThan $idx[$i - 1] }
    }
    It 'tries a candidate without a direct download, then the next one' {
        Mock Get-GetComicsPage { '<h1 class="post-title">No Links</h1><a href="https://mega.nz/x">MEGA</a>' }
        Mock Get-GetComicsPage { Read-Fixture 'post-main-server-elektra-saga.html' } -ParameterFilter { $Url -eq 'second' }
        $ranked = @([PSCustomObject]@{ Url = 'first' }, [PSCustomObject]@{ Url = 'second' })
        (Get-ComicPick -Ranked $ranked).Candidate.Url | Should -Be 'second'
        Get-ComicPick -Ranked @([PSCustomObject]@{ Url = 'first' }) | Should -BeNullOrEmpty
    }
}

Describe 'post pages' {
    It 'reads the main server layout' {
        $p = ConvertFrom-GetComicsPost -Html (Read-Fixture 'post-main-server-elektra-saga.html') -Url 'u'
        $p.Title | Should -Be 'The Elektra Saga #1 - 4 (1984)'
        $p.Size  | Should -Be '242 MB'
        $p.Items.Count | Should -Be 1
        $p.Items[0].DlsUrl | Should -Match '^https://getcomics\.org/dls/'
        $p.Items[0].SizeBytes | Should -Be (242MB)
    }
    It 'reads the volume list layout, PIXELDRAIN links only' {
        $p = ConvertFrom-GetComicsPost -Html (Read-Fixture 'post-volume-list-swamp-thing.html') -Url 'u'
        $p.Size | Should -Be '2.4 GB'
        $p.Items.Count | Should -Be 4
        $p.Items[0].Label | Should -Be 'Saga of the Swamp Thing Vol. 1 (2009) (590 MB)'
        $p.Items[0].SizeBytes | Should -Be (590MB)
        $p.Items[1].Label | Should -Be 'Saga of the Swamp Thing Vol. 2 (2009) (643 MB)'
        @($p.Items | Where-Object { $_.DlsUrl -notmatch '^https://getcomics\.org/dls/' }).Count | Should -Be 0
    }
    It 'falls back to the "Link 1" main-server link when a volume has no pixeldrain mirror' {
        $html = '<h1 class="post-title">W</h1><ul><li><strong>Watchmen #1 &#8211; 12 (1986) (509 MB) :<br /><a rel="nofollow" href="https://getcomics.org/dls/AAA" target="_blank"><span style="color: #ff0000;">Link 1</span></a> |<a rel="nofollow" href="https://getcomics.org/dls/BBB"><span>Link 2</span></a> | <a href="https://yadi.sk/d/x"><span>YanDisk</span></a></strong></li></ul>'
        $p = ConvertFrom-GetComicsPost -Html $html -Url 'u'
        $p.Items.Count | Should -Be 1
        $p.Items[0].DlsUrl | Should -Be 'https://getcomics.org/dls/AAA'
        $p.Items[0].Label | Should -Be 'Watchmen #1 - 12 (1986) (509 MB)'
    }
    It 'finds no items when only external hosts are offered' {
        $html = '<h1 class="post-title">X</h1><ul><li>X Vol. 1 (10 MB) :<br /><a href="https://datanodes.to/a"><span>DATANODES</span></a> | <a href="https://mega.nz/b"><span>MEGA</span></a></li></ul>'
        (ConvertFrom-GetComicsPost -Html $html -Url 'u').Items.Count | Should -Be 0
    }
}

Describe 'resolving a download' {
    It 'resolves pixeldrain through its info API' {
        Mock Resolve-GetComicsRedirect { 'https://pixeldrain.com/u/GHyEmhQX' }
        Mock Get-GetComicsPage { Read-Fixture 'pixeldrain-info.json' }
        $r = Resolve-ComicDownload -DlsUrl 'https://getcomics.org/dls/x'
        $r.Url      | Should -Be 'https://pixeldrain.com/api/file/GHyEmhQX?download'
        $r.FileName | Should -Be 'Saga of the Swamp Thing v01 (2009) (digital) (Marika-Empire).cbz'
        $r.Size     | Should -Be 619201729
        Should -Invoke Get-GetComicsPage -Times 1 -Exactly -ParameterFilter { $Url -eq 'https://pixeldrain.com/api/file/GHyEmhQX/info' }
    }
    It 'resolves a main-server file name and size' {
        Mock Resolve-GetComicsRedirect { 'https://fs3.comicfiles.ru/2026.04.01/The%20Elektra%20Saga%2001-04%20%281984%29.zip' }
        Mock Get-ComicRemoteSize { 1234 }
        $r = Resolve-ComicDownload -DlsUrl 'https://getcomics.org/dls/x'
        $r.FileName | Should -Be 'The Elektra Saga 01-04 (1984).zip'
        $r.Url  | Should -Match '^https://fs3\.comicfiles\.ru/'
        $r.Size | Should -Be 1234
    }
    It 'fails when the link does not redirect' {
        Mock Resolve-GetComicsRedirect { $null }
        { Resolve-ComicDownload -DlsUrl 'https://getcomics.org/dls/x' } | Should -Throw '*did not redirect*'
    }
}

Describe 'resumable download' {
    BeforeAll { Mock Start-Sleep { } }
    It 'decides append for 206 and restart for 200' {
        Get-ComicResumeMode -Offset 0 -Status 200   | Should -Be 'fresh'
        Get-ComicResumeMode -Offset 100 -Status 206 | Should -Be 'append'
        Get-ComicResumeMode -Offset 100 -Status 200 | Should -Be 'restart'
    }
    It 'appends to an existing .part when the server answers 206' {
        $path = Join-Path $TestDrive 'a.cbz'
        [System.IO.File]::WriteAllBytes("$path.part", [byte[]](1, 2, 3, 4))
        Mock Open-ComicDownload { New-Dl 206 10 ([byte[]](5, 6, 7, 8, 9, 10)) }
        Save-ComicFile -Url 'u' -Path $path -Size 10 | Should -Be 10
        [System.IO.File]::ReadAllBytes($path) | Should -Be ([byte[]](1..10))
        Test-Path -LiteralPath "$path.part" | Should -BeFalse
        Should -Invoke Open-ComicDownload -Times 1 -Exactly -ParameterFilter { $Offset -eq 4 }
    }
    It 'restarts from zero when the server answers 200 to a Range request' {
        $path = Join-Path $TestDrive 'b.cbz'
        [System.IO.File]::WriteAllBytes("$path.part", [byte[]](9, 9, 9, 9))
        Mock Open-ComicDownload { New-Dl 200 10 ([byte[]](1..10)) }
        Save-ComicFile -Url 'u' -Path $path -Size 10 | Should -Be 10
        [System.IO.File]::ReadAllBytes($path) | Should -Be ([byte[]](1..10))
    }
    It 'retries a dropped connection and resumes from the .part' {
        $path = Join-Path $TestDrive 'c.cbz'
        $script:opens = 0
        Mock Open-ComicDownload {
            $script:opens++
            if ($script:opens -eq 1) { return (New-Dl 200 10 ([byte[]](1, 2, 3, 4, 5, 6))) }
            New-Dl 206 10 ([byte[]](7, 8, 9, 10))
        }
        Save-ComicFile -Url 'u' -Path $path -Size 10 | Should -Be 10
        [System.IO.File]::ReadAllBytes($path) | Should -Be ([byte[]](1..10))
        $script:opens | Should -Be 2
    }
    It 'gives up after 3 retries and keeps the .part' {
        $path = Join-Path $TestDrive 'd.cbz'
        Mock Open-ComicDownload { throw 'boom' }
        { Save-ComicFile -Url 'u' -Path $path -Size 10 } | Should -Throw '*4 tries*'
        Should -Invoke Open-ComicDownload -Times 4 -Exactly
        Test-Path -LiteralPath $path | Should -BeFalse
    }
}

Describe 'zip handling' {
    BeforeAll {
        function New-TestZip {
            param([string]$Path, [hashtable]$Entries)
            $z = [System.IO.Compression.ZipFile]::Open($Path, 'Create')
            try {
                foreach ($k in $Entries.Keys) {
                    $w = New-Object System.IO.StreamWriter($z.CreateEntry($k).Open())
                    $w.Write($Entries[$k]); $w.Dispose()
                }
            } finally { $z.Dispose() }
        }
    }
    It 'extracts comic files flat, drops the folder and the zip' {
        $d = Join-Path $TestDrive 'zip1'; New-Item -ItemType Directory -Path $d | Out-Null
        New-TestZip (Join-Path $d 'Pack.zip') @{
            'Pack (1984)/Pack (01 of 04).cbr' = 'one'; 'Pack (1984)/Pack (02 of 04).cbz' = 'two'
            'Pack (1984)/readme.txt' = 'x'; '__MACOSX/Pack (1984)/._Pack (01 of 04).cbr' = 'junk' }
        $r = Expand-ComicZip -ZipPath (Join-Path $d 'Pack.zip')
        $r.Action | Should -Be 'extracted'
        $r.Extracted | Should -Be 2
        @(Get-ChildItem -LiteralPath $d -File).Name | Sort-Object | Should -Be @('Pack (01 of 04).cbr', 'Pack (02 of 04).cbz')
    }
    It 'renames an image-only zip to .cbz' {
        $d = Join-Path $TestDrive 'zip2'; New-Item -ItemType Directory -Path $d | Out-Null
        New-TestZip (Join-Path $d 'Book.zip') @{ '001.jpg' = 'a'; '002.jpg' = 'b' }
        (Expand-ComicZip -ZipPath (Join-Path $d 'Book.zip')).Action | Should -Be 'renamed'
        @(Get-ChildItem -LiteralPath $d -File).Name | Should -Be @('Book.cbz')
    }
    It 'skips an entry that already exists with the same size' {
        $d = Join-Path $TestDrive 'zip3'; New-Item -ItemType Directory -Path $d | Out-Null
        New-TestZip (Join-Path $d 'P.zip') @{ 'x/A.cbr' = 'abc'; 'x/B.cbr' = 'def' }
        [System.IO.File]::WriteAllText((Join-Path $d 'A.cbr'), 'ZZZ')
        $r = Expand-ComicZip -ZipPath (Join-Path $d 'P.zip')
        $r.Extracted | Should -Be 1
        $r.Skipped   | Should -Be 1
        [System.IO.File]::ReadAllText((Join-Path $d 'A.cbr')) | Should -Be 'ZZZ'
        Test-Path -LiteralPath (Join-Path $d 'P.zip') | Should -BeFalse
    }
    It 'keeps a zip with no comic files or images' {
        $d = Join-Path $TestDrive 'zip4'; New-Item -ItemType Directory -Path $d | Out-Null
        New-TestZip (Join-Path $d 'Odd.zip') @{ 'a.txt' = 'x' }
        (Expand-ComicZip -ZipPath (Join-Path $d 'Odd.zip')).Action | Should -Be 'kept'
        Test-Path -LiteralPath (Join-Path $d 'Odd.zip') | Should -BeTrue
    }
}

Describe 'job record' {
    BeforeAll {
        Mock Get-DlDataRoot { $TestDrive }
        $script:Items = @(
            [PSCustomObject]@{ Label = 'Vol 1'; DlsUrl = 'https://getcomics.org/dls/a'; SizeBytes = 100MB }
            [PSCustomObject]@{ Label = 'Vol 2'; DlsUrl = 'https://getcomics.org/dls/b'; SizeBytes = 50MB })
    }
    It 'carries every field the watchdog reads, at the agreed path' {
        $job = New-DlcomicsJob -Title 'T' -SeriesName 'S' -Destination (Join-Path $TestDrive 'dest') -Posts @('P') -Items $script:Items
        foreach ($f in 'id', 'status', 'title', 'message', 'pid', 'createdAt', 'startedAt', 'lastUpdate', 'completedAt', 'jobFile', 'logFile') {
            $job.PSObject.Properties.Name | Should -Contain $f
        }
        $job.status | Should -Be 'pending'
        $job.id | Should -Match '^[0-9a-f]{12}$'
        $job.total | Should -Be 2
        $job.totalBytes | Should -Be 150MB
        $job.jobFile | Should -Be (Join-Path (Join-Path (Join-Path $TestDrive 'dlcomics') 'jobs') "$($job.id).json")
        $job.logFile | Should -Be ([System.IO.Path]::ChangeExtension($job.jobFile, '.log'))
    }
    It 'round-trips and reports dltv-compatible status fields' {
        $job = New-DlcomicsJob -Title 'T' -SeriesName 'S' -Destination 'D' -Posts @('P') -Items $script:Items
        $job.doneBytes = 75MB; $job.speedBps = 5MB; $job.etaSec = 15; $job.status = 'running'
        Save-DlcomicsJob -Job $job -Strict
        $o = ConvertTo-DlcomicsStatusObject -Job (Read-DlcomicsJob $job.id)
        $o.progress | Should -Be 0.5
        $o.doneBytes | Should -Be 75MB
        $o.totalBytes | Should -Be 150MB
        $o.dlspeed | Should -Be 5MB
        $o.speedMBps | Should -Be 5
        $o.eta | Should -Be 15
        $o.filesTotal | Should -Be 2
        (Show-DlcomicsJobStatus -JobId $job.id -Json | Where-Object { $_ -isnot [bool] } | Out-String) | Should -Match '"id":\s*"' 
        Show-DlcomicsJobStatus -JobId 'nope' -Json | Out-Null
    }
    It 'completes only when every item is done' {
        $j = New-DlcomicsJob -Title 'T' -SeriesName 'S' -Destination 'D' -Posts @('P') -Items $script:Items
        $j.done = 1; $j.failed = @('Vol 2')
        Complete-DlcomicsJob -Job $j
        $j.status | Should -Be 'failed'
        $j.message | Should -Match 'Vol 2'
        $j.done = 2; $j.failed = @()
        Complete-DlcomicsJob -Job $j
        $j.status | Should -Be 'completed'
        $j.completedAt | Should -Not -BeNullOrEmpty
    }
    It 'reports a dead worker pid on an active job as orphaned' {
        Resolve-DlcomicsJobStatus ([PSCustomObject]@{ status = 'running'; pid = 2147483000 }) | Should -Be 'orphaned'
        Resolve-DlcomicsJobStatus ([PSCustomObject]@{ status = 'completed'; pid = 2147483000 }) | Should -Be 'completed'
        Resolve-DlcomicsJobStatus ([PSCustomObject]@{ status = 'running'; pid = $PID }) | Should -Be 'running'
    }
}

Describe 'Invoke-DlcomicsWorker' {
    BeforeAll {
        Mock Get-DlDataRoot { $TestDrive }
        Mock Start-Sleep { }
        Mock Resolve-ComicDownload { [PSCustomObject]@{ Url = "x://$DlsUrl"; FileName = 'one.cbz'; Size = 4 } } -ParameterFilter { $DlsUrl -eq 'A' }
        Mock Resolve-ComicDownload { throw 'link expired' } -ParameterFilter { $DlsUrl -eq 'B' }
        Mock Open-ComicDownload { New-Dl 200 4 ([byte[]](1, 2, 3, 4)) }
    }
    It 'saves what it can, marks the rest failed, and ends failed' {
        $dest = Join-Path $TestDrive 'Series'
        $items = @(
            [PSCustomObject]@{ Label = 'One'; DlsUrl = 'A'; SizeBytes = 4 }
            [PSCustomObject]@{ Label = 'Two'; DlsUrl = 'B'; SizeBytes = 4 })
        $job = New-DlcomicsJob -Title 'T' -SeriesName 'Series' -Destination $dest -Posts @('P') -Items $items
        Save-DlcomicsJob -Job $job -Strict
        $script:JobId = $job.id
        Invoke-DlcomicsWorker -Job (Read-DlcomicsJob $job.id)

        [System.IO.File]::ReadAllBytes((Join-Path $dest 'one.cbz')).Length | Should -Be 4
        $saved = Read-DlcomicsJob $job.id
        $saved.status | Should -Be 'failed'
        $saved.done   | Should -Be 1
        @($saved.failed) | Should -Be @('Two')
        $saved.pid | Should -Be $PID
        $saved.completedAt | Should -Not -BeNullOrEmpty
        @($saved.items)[0].status | Should -Be 'done'
        @($saved.items)[1].error | Should -Match 'link expired'
    }
    It 'resumes: done items are not downloaded again, and the job completes' {
        Mock Resolve-ComicDownload { [PSCustomObject]@{ Url = 'x://b'; FileName = 'two.cbz'; Size = 4 } } -ParameterFilter { $DlsUrl -eq 'B' }
        $job = Read-DlcomicsJob $script:JobId
        Invoke-DlcomicsWorker -Job $job
        $job.status | Should -Be 'completed'
        $job.done | Should -Be 2
        Test-Path -LiteralPath (Join-Path (Join-Path $TestDrive 'Series') 'two.cbz') | Should -BeTrue
        Should -Invoke Resolve-ComicDownload -Times 0 -Exactly -ParameterFilter { $DlsUrl -eq 'A' }
    }
    It 'skips a file already on disk with the expected size' {
        $dest = Join-Path $TestDrive 'Series2'
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $dest 'one.cbz'), [byte[]](9, 9, 9, 9))
        $job = New-DlcomicsJob -Title 'T' -SeriesName 'Series2' -Destination $dest -Posts @('P') `
                -Items @([PSCustomObject]@{ Label = 'One'; DlsUrl = 'A'; SizeBytes = 4 })
        Invoke-DlcomicsWorker -Job $job
        $job.status | Should -Be 'completed'
        [System.IO.File]::ReadAllBytes((Join-Path $dest 'one.cbz')) | Should -Be ([byte[]](9, 9, 9, 9))
    }
    It 'reports progress while a file streams and counts the file once in doneBytes' {
        Mock Save-ComicFile { & $OnProgress 4 1; [System.IO.File]::WriteAllBytes($Path, [byte[]](1, 2, 3, 4)); 4 }
        $dest = Join-Path $TestDrive 'Series3'
        $job = New-DlcomicsJob -Title 'T' -SeriesName 'Series3' -Destination $dest -Posts @('P') `
                -Items @([PSCustomObject]@{ Label = 'One'; DlsUrl = 'A'; SizeBytes = 4 })
        Invoke-DlcomicsWorker -Job $job
        $job.status | Should -Be 'completed'
        $job.doneBytes | Should -Be 4
    }
}
