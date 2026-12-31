BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-TestJob {
        param([string]$Title, [string]$Status = 'running')
        InModuleScope DlScripts -Parameters @{ Title = $Title; Status = $Status; Destination = (Join-Path $script:Root 'comics') } {
            $state = @{ items = @(@{ status = 'pending'; fileName = 'two.cbz' }) }
            $job = New-DlJob -Tool 'comics' -Title $Title -Destination $Destination -Unit items -Total 4 -State $state
            $job.status = $Status
            Save-DlJob -Job $job
            $job.id
        }
    }
    function script:Invoke-Remove {
        param([string]$Query, [switch]$Files)
        InModuleScope DlScripts -Parameters @{ Query = $Query; Files = [bool]$Files } { Invoke-DlRemove -Query $Query -Files:$Files }
    }
    function script:Test-TestJob {
        param([string]$Id)
        InModuleScope DlScripts -Parameters @{ Id = $Id } { Test-Path -LiteralPath (Get-DlJobPath -Id $Id) }
    }
}

Describe 'Invoke-DlRemove' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Comics = Join-Path $script:Root 'comics'
        New-Item -ItemType Directory -Path $script:Comics | Out-Null
        $script:Part = Join-Path $script:Comics 'two.cbz.part'
        $script:Done = Join-Path $script:Comics 'one.cbz'
        Set-Content -LiteralPath $script:Part, $script:Done -Value 'x'
        $script:Tv = Join-Path $script:Root 'TV'
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' }; destinations = @{ tv = $script:Tv; anime_series = (Join-Path $script:Root 'Anime') } }
        $script:Http = Use-DlFakeHttp
        $torrent = [pscustomobject]@{ hash = ('c' * 40); name = 'Dune Part Two'; state = 'uploading'; progress = 1; save_path = $script:Tv; content_path = (Join-Path $script:Tv 'Dune') }
        Add-DlFakeQBittorrent -Handler $script:Http -Torrent $torrent -File @{ ('c' * 40) = @() }
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is a visible command with a --files switch' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'remove').Hidden }) | Should -BeFalse
        (InModuleScope DlScripts { (Get-Command Invoke-DlRemove).Parameters['Files'].SwitchParameter }) | Should -BeTrue
    }

    It 'removes an unfinished job and says the finished files stay' {
        $id = New-TestJob 'Saga'
        $result = Invoke-Remove $id
        $result.status | Should -Be 'removed'
        $result.jobId | Should -Be $id
        $result.message | Should -BeLike "*unfinished files*Finished files stay in $($script:Comics)*"
        Test-TestJob $id | Should -BeFalse
        $script:Part | Should -Not -Exist
        $script:Done | Should -Exist
    }

    It 'removes only the record of a completed job' {
        $id = New-TestJob 'Saga' 'completed'
        $result = Invoke-Remove $id
        $result.message | Should -BeLike 'The job record is gone*'
        Test-TestJob $id | Should -BeFalse
        $script:Part | Should -Exist
    }

    It 'removes a torrent without deleting finished files' {
        $result = Invoke-Remove 'cccccccccccc'
        $result.status | Should -Be 'removed'
        $result.torrentId | Should -Be 'cccccccccccc'
        $result.destination | Should -Be $script:Tv
        $result.message | Should -BeLike 'Removed from qBittorrent. Deleted 0 unfinished*'
        $change = Get-DlFakeQBittorrentChange -Handler $script:Http
        $change | Should -BeLike 'delete *deleteFiles=false*'
    }

    It 'deletes a torrent''s finished files with --files and its id' {
        (Invoke-Remove 'cccccccccccc' -Files).status | Should -Be 'removed'
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeLike 'delete *deleteFiles=true*'
    }

    It 'lists the match and changes nothing for --files with a name' {
        $result = Invoke-Remove 'dune' -Files
        $result.status | Should -Be 'listed'
        $result.message | Should -BeLike '*needs an id*Nothing was changed*'
        $result.items[0].id | Should -Be 'cccccccccccc'
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -BeNullOrEmpty
    }

    It 'refuses --files for a job with a usage error before changing anything' {
        $id = New-TestJob 'Saga'
        { Invoke-Remove $id -Files } | Should -Throw '*only works for a torrent*'
        Test-TestJob $id | Should -BeTrue
        $script:Part | Should -Exist
        $thrown = InModuleScope DlScripts -Parameters @{ Id = $id } {
            try { Invoke-DlRemove -Query $Id -Files } catch { $_.Exception }
        }
        InModuleScope DlScripts -Parameters @{ Thrown = $thrown } { Test-DlUsageError -Exception $Thrown } | Should -BeTrue
    }

    It 'changes nothing when several downloads match' {
        $first = New-TestJob 'Show A'
        $second = New-TestJob 'Show B'
        $result = Invoke-Remove 'show'
        $result.status | Should -Be 'listed'
        $result.message | Should -Be '2 downloads match. Nothing was changed. Use an id: dl remove <id>'
        Test-TestJob $first | Should -BeTrue
        Test-TestJob $second | Should -BeTrue
    }
}
