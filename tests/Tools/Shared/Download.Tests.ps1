BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-TestTorrent {
        param([string]$Hash, [string]$Name, [string]$State = 'downloading', [double]$Progress = 0.5, [string]$Save = 'C:\save')
        [pscustomobject]@{ hash = $Hash; name = $Name; state = $State; progress = $Progress; save_path = $Save }
    }
    function script:New-TestJob {
        param([string]$Title, [string]$Status = 'running', [string]$Tool = 'comics', [hashtable]$State = @{})
        InModuleScope DlScripts -Parameters @{ Title = $Title; Status = $Status; Tool = $Tool; State = $State } {
            $job = New-DlJob -Tool $Tool -Title $Title -Destination 'D:\x' -Unit items -Total 4 -State $State
            $job.status = $Status
            Save-DlJob -Job $job
            $job.id
        }
    }
    function script:Find-Download {
        param([string]$Query, [string]$Action = 'remove')
        InModuleScope DlScripts -Parameters @{ Query = $Query; Action = $Action } { Find-DlDownload -Query $Query -Action $Action }
    }
    # The torrents (and their files, by hash) the fake qBittorrent has from now on.
    function script:Set-Torrent {
        param([object[]]$Torrent = @(), [hashtable]$File = @{})
        $script:Http = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent $Torrent -File $File
    }
}

Describe 'Find-DlDownload' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' } }
        Set-Torrent
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'finds a job by its id without asking qBittorrent' {
        $id = New-TestJob 'Saga'
        $found = Find-Download $id
        $found.match.Count | Should -Be 1
        $found.match[0].kind | Should -Be 'job'
        $found.match[0].id | Should -Be $id
        $found.match[0].label | Should -Match "^$id  comics  \S+  0/4  Saga$"
        $found.byName | Should -BeFalse
        $script:Http.GetRequests().Count | Should -Be 0
    }

    It 'finds torrents by the start of their hash, in any case, when no job has that id' {
        Set-Torrent @(
            (New-TestTorrent 'abcdef0123456789abcdef0123456789abcdef01' 'First'),
            (New-TestTorrent 'abcdef0123450000000000000000000000000000' 'Second'),
            (New-TestTorrent 'ffffff0123456789abcdef0123456789abcdef01' 'Other')
        )
        $found = Find-Download 'ABCDEF012345'
        @($found.match).Count | Should -Be 2
        $found.byName | Should -BeFalse
        $found.match[0].id | Should -Be 'abcdef012345'
        $found.match[0].label | Should -Be 'abcdef012345  torrent  downloading  50%  First'
    }

    It 'matches whole words of the name, jobs and torrents together' {
        New-TestJob 'Dune Part Two' | Out-Null
        New-TestJob 'Dunes of Mars' | Out-Null
        Set-Torrent @((New-TestTorrent ('1' * 40) 'Dune.Part.Two.2024.1080p'), (New-TestTorrent ('2' * 40) 'Dunedin'))
        $found = Find-Download 'dune part'
        @($found.match | ForEach-Object { $_.kind } | Sort-Object) | Should -Be @('job', 'torrent')
        $found.byName | Should -BeTrue
        (Find-Download 'dun').match.Count | Should -Be 0
    }

    It 'rejects a query with no words' {
        { Find-Download '  !!  ' } | Should -Throw '*Say which download*'
    }

    It 'counts a torrent an unfinished rom job added as that job, never as a second match' {
        $hash = 'a' * 40
        $id = New-TestJob 'Game Title' 'running' 'rom' @{ hash = $hash; owned = $true }
        Set-Torrent (New-TestTorrent $hash 'Game Title')
        $byName = Find-Download 'game title'
        @($byName.match).Count | Should -Be 1
        $byName.match[0].kind | Should -Be 'job'
        $byName.match[0].id | Should -Be $id
        $byHash = Find-Download ('a' * 12)
        @($byHash.match).Count | Should -Be 1
        $byHash.match[0].id | Should -Be $id
    }

    It 'keeps a torrent the user already had as a torrent, beside the rom job' {
        $hash = 'b' * 40
        New-TestJob 'Game Title' 'running' 'rom' @{ hash = $hash; owned = $false } | Out-Null
        Set-Torrent (New-TestTorrent $hash 'Game Title')
        @((Find-Download 'game title' 'remove').match | ForEach-Object { $_.kind } | Sort-Object) | Should -Be @('job', 'torrent')
    }

    It 'narrows several matches to the ones the action applies to, and keeps all when none apply' {
        $running = New-TestJob 'Show A' 'running'
        $paused = New-TestJob 'Show B' 'paused'
        Set-Torrent @(
            (New-TestTorrent ('c' * 40) 'Show C' 'downloading' 0.2),
            (New-TestTorrent ('d' * 40) 'Show D' 'stoppedDL' 0.2),
            (New-TestTorrent ('e' * 40) 'Show E' 'uploading' 1)
        )
        @((Find-Download 'show' 'pause').match | ForEach-Object { $_.title } | Sort-Object) | Should -Be @('Show A', 'Show C')
        @((Find-Download 'show' 'resume').match | ForEach-Object { $_.title } | Sort-Object) | Should -Be @('Show B', 'Show D')
        @((Find-Download 'show' 'remove').match).Count | Should -Be 5
    }

    It 'keeps every match when the action applies to none of them' {
        New-TestJob 'Zed One' 'running' | Out-Null
        New-TestJob 'Zed Two' 'running' | Out-Null
        @((Find-Download 'zed' 'resume').match).Count | Should -Be 2
    }

    It 'still finds jobs when qBittorrent does not answer, and says torrents were not searched' {
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('.', (New-DlFakeResponse -Fault))
        New-TestJob 'Saga' | Out-Null
        $found = Find-Download 'saga'
        @($found.match).Count | Should -Be 1
        $found.torrentsSearched | Should -BeFalse
        $none = InModuleScope DlScripts { Select-DlDownload -Tool 'pause' -Action pause -Query 'nothing here' }
        $none.Result.status | Should -Be 'notFound'
        $none.Result.message | Should -BeLike '*could not be searched*'
    }
}

Describe 'Select-DlDownload' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' } }
        Set-Torrent
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'lists several matches with their ids and changes nothing' {
        New-TestJob 'Show A' | Out-Null
        New-TestJob 'Show B' | Out-Null
        $pick = InModuleScope DlScripts { Select-DlDownload -Tool 'pause' -Action pause -Query 'show' }
        $pick.Download | Should -BeNullOrEmpty
        $pick.Result.status | Should -Be 'listed'
        $pick.Result.message | Should -Be '2 downloads match. Nothing was changed. Use an id: dl pause <id>'
        @($pick.Result.items).Count | Should -Be 2
        $pick.Result.items[0].label | Should -Not -BeNullOrEmpty
    }

    It 'needs an id for --files: a name lists even a single match' {
        Set-Torrent (New-TestTorrent ('f' * 40) 'Only One')
        $pick = InModuleScope DlScripts { Select-DlDownload -Tool 'remove' -Action remove -Query 'only one' -NeedsId }
        $pick.Download | Should -BeNullOrEmpty
        $pick.Result.status | Should -Be 'listed'
        $pick.Result.message | Should -BeLike '*needs an id*Nothing was changed*'
        $pick.Result.items[0].id | Should -Be 'ffffffffffff'
        $byId = InModuleScope DlScripts { Select-DlDownload -Tool 'remove' -Action remove -Query 'ffffffffffff' -NeedsId }
        $byId.Download.kind | Should -Be 'torrent'
    }

    It 'returns the one match' {
        $id = New-TestJob 'Saga'
        $pick = InModuleScope DlScripts { Select-DlDownload -Tool 'pause' -Action pause -Query 'saga' }
        $pick.Download.id | Should -Be $id
        $pick.Result | Should -BeNullOrEmpty
    }
}

Describe 'Remove-DlTorrentDownload' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Save = Join-Path $script:Root 'save'
        New-Item -ItemType Directory -Path (Join-Path $script:Save 'Pack') -Force | Out-Null
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' }; destinations = @{ tv = (Join-Path $script:Root 'lib-tv'); anime_series = (Join-Path $script:Root 'lib-anime') } }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Files = @()
        $script:Make = {
            param($Name, $Progress)
            $path = Join-Path $script:Save $Name
            [System.IO.File]::WriteAllText($path, 'data')
            $script:Files += [pscustomobject]@{ name = $Name; progress = $Progress; size = 4 }
        }
        $script:Torrent = { param($State = 'downloading') [pscustomobject]@{ hash = ('a' * 40); name = 'Pack'; state = $State; save_path = $script:Save; content_path = (Join-Path $script:Save 'Pack') } }
        $script:Remove = {
            param($Torrent, [switch]$DeleteFiles)
            Set-Torrent $Torrent @{ $Torrent.hash = $script:Files }
            InModuleScope DlScripts -Parameters @{ Torrent = $Torrent; DeleteFiles = [bool]$DeleteFiles } { Remove-DlTorrentDownload -Torrent $Torrent -DeleteFiles:$DeleteFiles }
        }
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'deletes only partly downloaded files: progress 0 and 1 survive' {
        & $script:Make 'Pack/partial.bin' 0.4
        & $script:Make 'Pack/untouched.bin' 0
        & $script:Make 'Pack/finished.bin' 1
        $message = & $script:Remove (& $script:Torrent)
        Test-Path (Join-Path $script:Save 'Pack/partial.bin') | Should -BeFalse
        Test-Path (Join-Path $script:Save 'Pack/untouched.bin') | Should -BeTrue
        Test-Path (Join-Path $script:Save 'Pack/finished.bin') | Should -BeTrue
        Test-Path (Join-Path $script:Save 'Pack') | Should -BeTrue
        $message | Should -BeLike "*Deleted 1 unfinished*Finished files stay in $($script:Save)*"
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeLike 'delete *deleteFiles=false*'
    }

    It 'removes the torrent folder once nothing is left in it, never the save path' {
        & $script:Make 'Pack/partial.bin' 0.4
        & $script:Remove (& $script:Torrent) | Out-Null
        Test-Path (Join-Path $script:Save 'Pack') | Should -BeFalse
        Test-Path $script:Save | Should -BeTrue
    }

    It 'never deletes a file whose path leaves the save path' {
        $outside = Join-Path $script:Root 'outside.bin'
        [System.IO.File]::WriteAllText($outside, 'precious')
        $script:Files = @([pscustomobject]@{ name = '../outside.bin'; progress = 0.5; size = 8 })
        & $script:Remove (& $script:Torrent) | Out-Null
        Test-Path $outside | Should -BeTrue
    }

    It 'deletes nothing while qBittorrent is checking or moving the torrent' -TestCases @(
        @{ State = 'checkingDL' }, @{ State = 'checkingResumeData' }, @{ State = 'moving' }
    ) {
        & $script:Make 'Pack/partial.bin' 0.4
        $message = & $script:Remove (& $script:Torrent $State)
        Test-Path (Join-Path $script:Save 'Pack/partial.bin') | Should -BeTrue
        @($script:Http.GetRequests() | Where-Object { [string]$_.Uri -like '*/torrents/files*' }).Count | Should -Be 0
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeLike 'delete *'
        $message | Should -BeLike '*no file was deleted*'
    }

    It 'asks qBittorrent to delete every file with -DeleteFiles and touches no file itself' {
        & $script:Make 'Pack/finished.bin' 1
        $message = & $script:Remove (& $script:Torrent) -DeleteFiles
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeLike 'delete *deleteFiles=true*'
        @($script:Http.GetRequests() | Where-Object { [string]$_.Uri -like '*/torrents/files*' }).Count | Should -Be 0
        Test-Path (Join-Path $script:Save 'Pack/finished.bin') | Should -BeTrue
        $message | Should -BeLike '*with all its files*'
    }

    It 'removes the show folders it leaves empty, never the library root' {
        $season = Join-Path $script:Root 'lib-tv/Show/Season 04'
        New-Item -ItemType Directory -Path $season -Force | Out-Null
        $torrent = & $script:Torrent
        $torrent.save_path = $season
        & $script:Remove $torrent | Out-Null
        Test-Path -LiteralPath (Join-Path $script:Root 'lib-tv/Show') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Root 'lib-tv') | Should -BeTrue
    }

    It 'with -DeleteFiles waits until qBittorrent deleted the files, then cleans up' {
        $season = Join-Path $script:Root 'lib-tv/Show/Season 04'
        New-Item -ItemType Directory -Path $season -Force | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $season 'a.mkv'), [byte[]](1))
        $torrent = & $script:Torrent
        $torrent.save_path = $season
        $torrent.content_path = Join-Path $season 'a.mkv'
        Mock -ModuleName DlScripts Wait-DlDelay { if ($script:Waited++ -eq 2) { Remove-Item -LiteralPath (Join-Path $script:Root 'lib-tv/Show/Season 04/a.mkv') } }
        $script:Waited = 0
        & $script:Remove $torrent -DeleteFiles | Out-Null
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 3 -Exactly
        Test-Path -LiteralPath (Join-Path $script:Root 'lib-tv/Show') | Should -BeFalse
    }

    It 'with -DeleteFiles waits no more than five tries when the files stay' {
        $season = Join-Path $script:Root 'lib-tv/Show/Season 04'
        New-Item -ItemType Directory -Path $season -Force | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $season 'a.mkv'), [byte[]](1))
        $torrent = & $script:Torrent
        $torrent.save_path = $season
        $torrent.content_path = Join-Path $season 'a.mkv'
        & $script:Remove $torrent -DeleteFiles | Out-Null
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 5 -Exactly
        Test-Path -LiteralPath (Join-Path $season 'a.mkv') | Should -BeTrue
    }

    It 'retries a locked file and then deletes it' -Skip:($env:OS -ne 'Windows_NT') {
        & $script:Make 'Pack/partial.bin' 0.4
        $script:Lock = [System.IO.File]::Open((Join-Path $script:Save 'Pack/partial.bin'), 'Open', 'Read', 'None')
        Mock -ModuleName DlScripts Wait-DlDelay { $script:Lock.Dispose() }
        & $script:Remove (& $script:Torrent) | Out-Null
        Test-Path (Join-Path $script:Save 'Pack/partial.bin') | Should -BeFalse
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 1 -Exactly
    }

    It 'warns after five tries when a file stays locked' -Skip:($env:OS -ne 'Windows_NT') {
        & $script:Make 'Pack/partial.bin' 0.4
        $script:Lock = [System.IO.File]::Open((Join-Path $script:Save 'Pack/partial.bin'), 'Open', 'Read', 'None')
        $log = Join-Path $script:Root 'dl.log'
        InModuleScope DlScripts -Parameters @{ Log = $log } { param($Log) Set-DlLogOption -FilePath $Log }
        try {
            & $script:Remove (& $script:Torrent) | Out-Null
        } finally {
            $script:Lock.Dispose()
        }
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 4 -Exactly
        @(@(Get-Content -LiteralPath $log) -like '*`[WARN`]*Could not delete*partial.bin*').Count | Should -Be 1
        Test-Path (Join-Path $script:Save 'Pack/partial.bin') | Should -BeTrue
    }
}
