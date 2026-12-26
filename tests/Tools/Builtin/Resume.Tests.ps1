BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-TestJob {
        param([string]$Title, [string]$Status = 'paused')
        InModuleScope DlScripts -Parameters @{ Title = $Title; Status = $Status } {
            $job = New-DlJob -Tool 'comics' -Title $Title -Destination 'D:\x' -Unit items -Total 4
            $job.status = $Status
            $job.message = 'all done'
            Save-DlJob -Job $job
            $job.id
        }
    }
    function script:Invoke-Resume {
        param([string]$Query)
        InModuleScope DlScripts -Parameters @{ Query = $Query } { Invoke-DlResume -Query $Query }
    }
}

Describe 'Invoke-DlResume' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-DlQBittorrentUrl { 'http://qbit' }
        $script:Torrents = @()
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { $script:Torrents }
        Mock -ModuleName DlScripts Start-QBittorrentTorrent { }
        Mock -ModuleName DlScripts Resume-DlJob { $true }
        Mock -ModuleName DlScripts Invoke-DlJobWorker { throw 'resume must not run a worker in this process' }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is a visible command' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'resume').Hidden }) | Should -BeFalse
    }

    It 'starts the worker detached and returns started at once' {
        $id = New-TestJob 'Saga'
        $result = Invoke-Resume $id
        $result.status | Should -Be 'started'
        $result.jobId | Should -Be $id
        $result.destination | Should -Be 'D:\x'
        Should -Invoke -ModuleName DlScripts Resume-DlJob -Times 1 -Exactly -ParameterFilter { $Id -eq $id }
        Should -Invoke -ModuleName DlScripts Invoke-DlJobWorker -Times 0 -Exactly
    }

    It 'says so when the job already has a live worker' {
        Mock -ModuleName DlScripts Resume-DlJob { $false }
        $result = Invoke-Resume (New-TestJob 'Saga' 'failed')
        $result.status | Should -Be 'started'
        $result.message | Should -BeLike '*already running*'
    }

    It 'returns saved for a completed job and starts nothing' {
        $result = Invoke-Resume (New-TestJob 'Saga' 'completed')
        $result.status | Should -Be 'saved'
        $result.message | Should -Be 'all done'
        $result.paths | Should -Be @('D:\x')
        Should -Invoke -ModuleName DlScripts Resume-DlJob -Times 0 -Exactly
    }

    It 'starts a stopped torrent and reports it queued at its save path' {
        $script:Torrents = @([pscustomobject]@{ hash = ('b' * 40); name = 'Dune'; state = 'stoppedDL'; progress = 0.3; save_path = 'D:\TV' })
        $result = Invoke-Resume 'dune'
        $result.status | Should -Be 'queued'
        $result.torrentId | Should -Be 'bbbbbbbbbbbb'
        $result.destination | Should -Be 'D:\TV'
        Should -Invoke -ModuleName DlScripts Start-QBittorrentTorrent -Times 1 -Exactly -ParameterFilter { $Hash -eq ('b' * 40) }
    }

    It 'changes nothing when several downloads match' {
        New-TestJob 'Show A' | Out-Null
        New-TestJob 'Show B' | Out-Null
        $result = Invoke-Resume 'show'
        $result.status | Should -Be 'listed'
        Should -Invoke -ModuleName DlScripts Resume-DlJob -Times 0 -Exactly
    }

    It 'reports notFound for an unknown id' {
        (Invoke-Resume 'aaaaaaaaaaaa').status | Should -Be 'notFound'
    }
}
