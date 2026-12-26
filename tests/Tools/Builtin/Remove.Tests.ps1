BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-TestJob {
        param([string]$Title, [string]$Status = 'running')
        InModuleScope DlScripts -Parameters @{ Title = $Title; Status = $Status } {
            $job = New-DlJob -Tool 'comics' -Title $Title -Destination 'D:\x' -Unit items -Total 4
            $job.status = $Status
            Save-DlJob -Job $job
            $job.id
        }
    }
    function script:Invoke-Remove {
        param([string]$Query, [switch]$Files)
        InModuleScope DlScripts -Parameters @{ Query = $Query; Files = [bool]$Files } { Invoke-DlRemove -Query $Query -Files:$Files }
    }
}

Describe 'Invoke-DlRemove' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
        Mock -ModuleName DlScripts Get-DlQBittorrentUrl { 'http://qbit' }
        $script:Torrents = @([pscustomobject]@{ hash = ('c' * 40); name = 'Dune Part Two'; state = 'uploading'; progress = 1; save_path = 'D:\TV' })
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { $script:Torrents }
        Mock -ModuleName DlScripts Remove-DlJob { }
        Mock -ModuleName DlScripts Remove-DlTorrentDownload { 'did it' }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is a visible command with a --files switch' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'remove').Hidden }) | Should -BeFalse
        (InModuleScope DlScripts { (Get-Command Invoke-DlRemove).Parameters['Files'].SwitchParameter }) | Should -BeTrue
    }

    It 'removes an unfinished job and says the finished files stay' {
        $id = New-TestJob 'Saga'
        $result = Invoke-Remove $id
        $result.status | Should -Be 'removed'
        $result.jobId | Should -Be $id
        $result.message | Should -BeLike '*unfinished files*Finished files stay in D:\x*'
        Should -Invoke -ModuleName DlScripts Remove-DlJob -Times 1 -Exactly -ParameterFilter { $Id -eq $id }
    }

    It 'removes only the record of a completed job' {
        $result = Invoke-Remove (New-TestJob 'Saga' 'completed')
        $result.message | Should -BeLike 'The job record is gone*'
    }

    It 'removes a torrent without deleting finished files' {
        $result = Invoke-Remove 'cccccccccccc'
        $result.status | Should -Be 'removed'
        $result.torrentId | Should -Be 'cccccccccccc'
        $result.destination | Should -Be 'D:\TV'
        $result.message | Should -Be 'did it'
        Should -Invoke -ModuleName DlScripts Remove-DlTorrentDownload -Times 1 -Exactly -ParameterFilter { -not $DeleteFiles }
    }

    It 'deletes a torrent''s finished files with --files and its id' {
        (Invoke-Remove 'cccccccccccc' -Files).status | Should -Be 'removed'
        Should -Invoke -ModuleName DlScripts Remove-DlTorrentDownload -Times 1 -Exactly -ParameterFilter { $DeleteFiles }
    }

    It 'lists the match and changes nothing for --files with a name' {
        $result = Invoke-Remove 'dune' -Files
        $result.status | Should -Be 'listed'
        $result.message | Should -BeLike '*needs an id*Nothing was changed*'
        $result.items[0].id | Should -Be 'cccccccccccc'
        Should -Invoke -ModuleName DlScripts Remove-DlTorrentDownload -Times 0 -Exactly
    }

    It 'refuses --files for a job with a usage error before changing anything' {
        $id = New-TestJob 'Saga'
        { Invoke-Remove $id -Files } | Should -Throw '*only works for a torrent*'
        Should -Invoke -ModuleName DlScripts Remove-DlJob -Times 0 -Exactly
        $thrown = InModuleScope DlScripts -Parameters @{ Id = $id } {
            try { Invoke-DlRemove -Query $Id -Files } catch { $_.Exception }
        }
        InModuleScope DlScripts -Parameters @{ Thrown = $thrown } { Test-DlUsageError -Exception $Thrown } | Should -BeTrue
    }

    It 'changes nothing when several downloads match' {
        New-TestJob 'Show A' | Out-Null
        New-TestJob 'Show B' | Out-Null
        $result = Invoke-Remove 'show'
        $result.status | Should -Be 'listed'
        $result.message | Should -Be '2 downloads match. Nothing was changed. Use an id: dl remove <id>'
        Should -Invoke -ModuleName DlScripts Remove-DlJob -Times 0 -Exactly
        Should -Invoke -ModuleName DlScripts Remove-DlTorrentDownload -Times 0 -Exactly
    }
}
