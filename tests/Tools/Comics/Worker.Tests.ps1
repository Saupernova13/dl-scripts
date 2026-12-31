# The comics worker and its control, with the real GetComics and PixelDrain clients and downloader: the dls
# redirects and the files are the fake HTTP handler. Packs are really unpacked, inside the test root.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-ZipBytes {
        param([hashtable]$Entries)
        $path = Join-Path ([System.IO.Path]::GetTempPath()) ('dlt-zip-' + [guid]::NewGuid().ToString('N') + '.zip')
        New-DlTestZip -Path $path -Entries $Entries
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Remove-Item -LiteralPath $path -Force
        return , $bytes
    }
    function script:New-ComicJob {
        param([object[]]$Items, [string]$Folder)
        $items = @($Items | ForEach-Object { [pscustomobject]@{ label = $_.label; dlsUrl = $_.dlsUrl; sizeBytes = [long]$_.sizeBytes; fileName = ''; status = $(if ($_.status) { $_.status } else { 'pending' }); error = '' } })
        InModuleScope DlScripts -Parameters @{ Items = $items; Folder = $Folder } {
            $total = [long](@($Items | ForEach-Object { $_.sizeBytes } | Measure-Object -Sum).Sum)
            New-DlJob -Tool 'comics' -Title 'Saga' -Destination $Folder -Unit bytes -Total $total -State @{ series = 'Saga'; posts = @('P'); items = $Items }
        }
    }
    # A dls link redirects to $script:Location, or to a file named $script:Names on a test host that serves
    # $script:Payloads. A link ending BAD does not redirect.
    function script:Set-Site {
        $script:Http = Use-DlFakeHttp
        foreach ($key in 'A', 'B') {
            $location = if ($script:Location) { $script:Location } else { "https://files.test/$($key.ToLowerInvariant())/$($script:Names["https://getcomics.org/dls/$key"])" }
            $script:Http.AddRoute("^GET https://getcomics\.org/dls/$key\n", (New-DlFakeResponse -Status 302 -Headers @{ Location = $location }))
            $script:Http.AddRoute("^GET https://files\.test/$($key.ToLowerInvariant())/", (New-DlFakeResponse -Bytes $script:Payloads[$key.ToLowerInvariant()]))
        }
        $script:Http.AddRoute('^GET https://getcomics\.org/dls/BAD', (New-DlFakeResponse -Status 200))
        foreach ($route in $script:Routes) { $script:Http.AddRoute($route[0], $route[1]) }
    }
    function script:Get-Asked { param([string]$Match) @($script:Http.GetRequests() | Where-Object { ([string]$_.Uri) -match $Match }) }
    function script:Invoke-Worker {
        param([string]$Id)
        Set-Site
        InModuleScope DlScripts -Parameters @{ Id = $Id } {
            $job = Get-DlJobRecord -Id $Id
            $outcome = Invoke-DlComicsJob -Job $job
            @{ Job = $job; Outcome = $outcome }
        }
    }
}

Describe 'Invoke-DlComicsJob' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Folder = Join-Path $script:Root 'Saga'
        $script:Log = Join-Path $script:Root 'dl.log'
        InModuleScope DlScripts -Parameters @{ Log = $script:Log } { param($Log) Set-DlLogOption -Quiet:$true -FilePath $Log }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Payloads = @{ a = [byte[]](1, 2, 3, 4); b = [byte[]](5, 6, 7, 8, 9, 10) }
        $script:Names = @{ 'https://getcomics.org/dls/A' = 'one.cbz'; 'https://getcomics.org/dls/B' = 'two.cbz' }
        $script:Location = ''
        $script:Routes = @()
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'downloads every item, reports progress and counts each file once' {
        $job = New-ComicJob @(@{ label = 'One'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 100 }, @{ label = 'Two'; dlsUrl = 'https://getcomics.org/dls/B'; sizeBytes = 100 }) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        $run.Outcome.Message | Should -Be "2 files saved to $($script:Folder)"
        [System.IO.File]::ReadAllBytes((Join-Path $script:Folder 'one.cbz')) | Should -Be $script:Payloads['a']
        [System.IO.File]::ReadAllBytes((Join-Path $script:Folder 'two.cbz')) | Should -Be $script:Payloads['b']
        $run.Job.progress.done | Should -Be 10
        $run.Job.progress.total | Should -Be 10
        $run.Job.progress.current | Should -Be ''
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'done')
        @($run.Job.state.items | ForEach-Object { $_.sizeBytes }) | Should -Be @(4, 6)
        @($run.Job.state.items | ForEach-Object { $_.fileName }) | Should -Be @('one.cbz', 'two.cbz')
    }

    It 'saves what it can, records the failure on the item and ends failed naming the file' {
        $job = New-ComicJob @(@{ label = 'One'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 4 }, @{ label = 'Two'; dlsUrl = 'https://getcomics.org/dls/BAD'; sizeBytes = 4 }, @{ label = 'Three'; dlsUrl = 'https://getcomics.org/dls/B'; sizeBytes = 6 }) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'failed'
        $run.Outcome.Message | Should -Be '1 of 3 files failed: Two'
        @($run.Job.state.items | ForEach-Object { $_.status }) | Should -Be @('done', 'failed', 'done')
        $run.Job.state.items[1].error | Should -Be 'the download link did not redirect'
        $run.Job.progress.done | Should -Be 10
        Test-Path -LiteralPath (Join-Path $script:Folder 'two.cbz') | Should -BeTrue
    }

    It 'resumes: done items are not downloaded again and the job completes' {
        $job = New-ComicJob @(@{ label = 'One'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 4; status = 'done' }, @{ label = 'Two'; dlsUrl = 'https://getcomics.org/dls/B'; sizeBytes = 6 }) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        @(Get-Asked 'getcomics\.org/dls/').Count | Should -Be 1
        @(Get-Asked 'files\.test').Count | Should -Be 1
        Test-Path -LiteralPath (Join-Path $script:Folder 'one.cbz') | Should -BeFalse
    }

    It 'does not count a half-streamed file twice when a job resumes' {
        $job = New-ComicJob @(@{ label = 'One'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 100; status = 'done' }, @{ label = 'Two'; dlsUrl = 'https://getcomics.org/dls/B'; sizeBytes = 6 }) $script:Folder
        InModuleScope DlScripts -Parameters @{ Id = $job.id } {
            $stale = Get-DlJobRecord -Id $Id
            $stale.progress.done = 100 + 3
            Save-DlJob -Job $stale
        }
        # A worker that started from the saved progress would end at 109, not 106.
        $run = (Invoke-Worker $job.id).Job
        $run.progress.done | Should -Be 106
        $run.progress.total | Should -Be 106
    }

    It 'resolves pixeldrain links through the info API and takes the name and size from it' {
        $script:Location = 'https://pixeldrain.com/u/GHyEmhQX'
        $script:Routes = @(
            , @('^GET https://pixeldrain\.com/api/file/GHyEmhQX/info\n', (New-DlFakeResponse -Json @{ name = 'Saga v01 (2009).cbz'; size = 4 }))
            , @('^GET https://pixeldrain\.com/api/file/GHyEmhQX\?download', (New-DlFakeResponse -Bytes ([byte[]](1, 2, 3, 4))))
        )
        $job = New-ComicJob @(@{ label = 'One'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 999 }) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        @(Get-Asked 'api/file/GHyEmhQX\?download').Count | Should -Be 1
        Test-Path -LiteralPath (Join-Path $script:Folder 'Saga v01 (2009).cbz') | Should -BeTrue
        $run.Job.progress.total | Should -Be 4
    }

    It 'takes a main-server file name from the url, decoded' {
        $script:Location = 'https://files.test/a/The%20Elektra%20Saga%2001-04%20%281984%29.cbz?token=1'
        $job = New-ComicJob @(@{ label = 'One'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 4 }) $script:Folder
        Invoke-Worker $job.id | Out-Null
        Test-Path -LiteralPath (Join-Path $script:Folder 'The Elektra Saga 01-04 (1984).cbz') | Should -BeTrue
    }

    It 'unpacks a zip of comics flat into the folder and deletes the zip' {
        $script:Payloads['a'] = New-ZipBytes @{ 'Pack (1984)/Pack (01 of 04).cbr' = 'one'; 'Pack (1984)/Pack (02 of 04).cbz' = 'two'; 'Pack (1984)/readme.txt' = 'x'; '__MACOSX/Pack (1984)/._Pack (01 of 04).cbr' = 'junk' }
        $script:Names['https://getcomics.org/dls/A'] = 'Pack.zip'
        $job = New-ComicJob @(@{ label = 'Pack'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 1 }) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $script:Folder -File | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Pack (01 of 04).cbr', 'Pack (02 of 04).cbz')
        $run.Job.progress.done | Should -Be $script:Payloads['a'].Length
    }

    It 'renames an image-only zip to .cbz' {
        $script:Payloads['a'] = New-ZipBytes @{ '001.jpg' = 'a'; '002.jpg' = 'b' }
        $script:Names['https://getcomics.org/dls/A'] = 'Book.zip'
        $job = New-ComicJob @(@{ label = 'Book'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 1 }) $script:Folder
        Invoke-Worker $job.id | Out-Null
        @(Get-ChildItem -LiteralPath $script:Folder -File | ForEach-Object { $_.Name }) | Should -Be @('Book.cbz')
    }

    It 'keeps a zip with no comic files or images, with a warning' {
        $script:Payloads['a'] = New-ZipBytes @{ 'a.txt' = 'x' }
        $script:Names['https://getcomics.org/dls/A'] = 'Odd.zip'
        $job = New-ComicJob @(@{ label = 'Odd'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 1 }) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $script:Folder -Force | ForEach-Object { $_.Name }) | Should -Be @('Odd.zip')
        @(Get-Content -LiteralPath $script:Log | Where-Object { $_ -match 'WARN' }).Count | Should -Be 1
    }

    It 'fails the item and keeps the pack when a pack is not an archive' {
        $script:Names['https://getcomics.org/dls/B'] = 'Pack.rar'
        $job = New-ComicJob @(@{ label = 'Rar'; dlsUrl = 'https://getcomics.org/dls/B'; sizeBytes = 1 }) $script:Folder
        $run = Invoke-Worker $job.id
        $run.Outcome.Status | Should -Be 'failed'
        $run.Job.state.items[0].error | Should -Match 'is not a zip, 7z or rar archive'
        @(Get-ChildItem -LiteralPath $script:Folder -Force | ForEach-Object { $_.Name }) | Should -Be @('Pack.rar')
    }

    It 'keeps comics of the same name from two packs, and drops an identical one' {
        $script:Payloads['a'] = New-ZipBytes @{ 'Saga 01.cbz' = 'first' }
        $script:Payloads['b'] = New-ZipBytes @{ 'Saga 01.cbz' = 'second' }
        $script:Names['https://getcomics.org/dls/A'] = 'PackA.zip'
        $script:Names['https://getcomics.org/dls/B'] = 'PackB.zip'
        $job = New-ComicJob @(@{ label = 'A'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 1 }, @{ label = 'B'; dlsUrl = 'https://getcomics.org/dls/B'; sizeBytes = 1 }) $script:Folder
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $script:Folder -Force | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Saga 01 (2).cbz', 'Saga 01.cbz')
        Get-Content -LiteralPath (Join-Path $script:Folder 'Saga 01.cbz') -Raw | Should -Be 'first'
        Get-Content -LiteralPath (Join-Path $script:Folder 'Saga 01 (2).cbz') -Raw | Should -Be 'second'
        $script:Payloads['b'] = $script:Payloads['a']
        $again = New-ComicJob @(@{ label = 'B'; dlsUrl = 'https://getcomics.org/dls/B'; sizeBytes = 1 }) $script:Folder
        (Invoke-Worker $again.id).Outcome.Status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $script:Folder -Force | ForEach-Object { $_.Name }).Count | Should -Be 2
    }

    It 'unpacks a rar pack by its signature, whatever it is called' {
        $script:Payloads['a'] = New-ZipBytes @{ 'Pack/Saga 02.cbr' = 'two' }
        $script:Names['https://getcomics.org/dls/A'] = 'Pack.rar'
        $job = New-ComicJob @(@{ label = 'Pack'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 1 }) $script:Folder
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $script:Folder -Force | ForEach-Object { $_.Name }) | Should -Be @('Saga 02.cbr')
    }

    It 'names an image-only rar and 7z pack by its kind' {
        $script:Payloads['a'] = New-ZipBytes @{ '001.jpg' = 'a' }
        $script:Payloads['b'] = New-ZipBytes @{ '001.png' = 'b' }
        $script:Names['https://getcomics.org/dls/A'] = 'Book.rar'
        $script:Names['https://getcomics.org/dls/B'] = 'Tome.7z'
        $job = New-ComicJob @(@{ label = 'A'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 1 }, @{ label = 'B'; dlsUrl = 'https://getcomics.org/dls/B'; sizeBytes = 1 }) $script:Folder
        (Invoke-Worker $job.id).Outcome.Status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $script:Folder -Force | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Book.cbr', 'Tome.cb7')
    }

    It 'runs end to end through the job runner, which records the outcome' {
        $job = New-ComicJob @(@{ label = 'One'; dlsUrl = 'https://getcomics.org/dls/A'; sizeBytes = 4 }) $script:Folder
        Set-Site
        $record = InModuleScope DlScripts -Parameters @{ Id = $job.id } { Invoke-DlJobWorker -Id $Id }
        $record.status | Should -Be 'completed'
        $record.message | Should -Be "1 files saved to $($script:Folder)"
        $record.pid | Should -Be $PID
    }
}

Describe 'Invoke-DlComicsControl' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        foreach ($name in 'a.cbz.part', 'b.cbz.part', 'c.cbz.part', 'done.cbz', 'other.cbz.part') {
            [System.IO.File]::WriteAllBytes((Join-Path $script:Root $name), [byte[]](1))
        }
        New-Item -ItemType Directory -Path (Join-Path $script:Root '.unpack') | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $script:Root '.unpack/x.jpg'), [byte[]](1))
        $items = @(
            [pscustomobject]@{ status = 'failed'; fileName = 'a.cbz' },
            [pscustomobject]@{ status = 'pending'; fileName = 'b.cbz' },
            [pscustomobject]@{ status = 'pending'; fileName = '' },
            [pscustomobject]@{ status = 'done'; fileName = 'done.cbz' }
        )
        $script:Job = [pscustomobject]@{ destination = $script:Root; state = [pscustomobject]@{ items = $items } }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'removes the .part of items not done and the .unpack folder, keeping finished files' {
        InModuleScope DlScripts -Parameters @{ Job = $script:Job } { Invoke-DlComicsControl -Job $Job -Action remove }
        Test-Path (Join-Path $script:Root 'a.cbz.part') | Should -BeFalse
        Test-Path (Join-Path $script:Root 'b.cbz.part') | Should -BeFalse
        Test-Path (Join-Path $script:Root '.unpack') | Should -BeFalse
        Test-Path (Join-Path $script:Root 'done.cbz') | Should -BeTrue
        Test-Path (Join-Path $script:Root 'c.cbz.part') | Should -BeTrue
        Test-Path (Join-Path $script:Root 'other.cbz.part') | Should -BeTrue
    }

    It 'deletes nothing for check and pause' {
        foreach ($action in 'check', 'pause') {
            InModuleScope DlScripts -Parameters @{ Job = $script:Job; Action = $action } { Invoke-DlComicsControl -Job $Job -Action $Action }
        }
        Test-Path (Join-Path $script:Root 'a.cbz.part') | Should -BeTrue
        Test-Path (Join-Path $script:Root '.unpack') | Should -BeTrue
    }
}
