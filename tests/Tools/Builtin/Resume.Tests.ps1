BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-TestJob {
        param([string]$Title, [string]$Status = 'paused', [int]$ProcessId = 0)
        InModuleScope DlScripts -Parameters @{ Title = $Title; Status = $Status; ProcessId = $ProcessId } {
            $job = New-DlJob -Tool 'comics' -Title $Title -Destination 'D:\x' -Unit items -Total 4
            $job.status = $Status
            $job.message = 'all done'
            $job.pid = $ProcessId
            Save-DlJob -Job $job
            $job.id
        }
    }
    function script:Invoke-Resume {
        param([string]$Query)
        InModuleScope DlScripts -Parameters @{ Query = $Query } { Invoke-DlResume -Query $Query }
    }
    function script:Get-TestJobStatus {
        param([string]$Id)
        InModuleScope DlScripts -Parameters @{ Id = $Id } { (Get-DlJobRecord -Id $Id).status }
    }
}

Describe 'Invoke-DlResume' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
        Mock -ModuleName DlScripts Get-DlProcessStartTime { [datetime]::UtcNow.AddMinutes(-11) }
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' } }
        $script:Http = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Http
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is a visible command' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'resume').Hidden }) | Should -BeFalse
    }

    It 'starts the worker detached and returns started at once' {
        $id = New-TestJob 'Saga'
        $result = Invoke-Resume $id
        $result.status | Should -Be 'started'
        $result.jobId | Should -Be $id
        $result.destination | Should -Be 'D:\x'
        Get-TestJobStatus $id | Should -Be 'pending'
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly -ParameterFilter {
            $Name -eq $id -and ($ArgumentList -join ' ') -like "* -File *dl.ps1 worker $id"
        }
    }

    It 'says so when the job already has a live worker' {
        $result = Invoke-Resume (New-TestJob 'Saga' 'running' 4242)
        $result.status | Should -Be 'started'
        $result.message | Should -BeLike '*already running*'
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 0 -Exactly
    }

    It 'returns saved for a completed job and starts nothing' {
        $result = Invoke-Resume (New-TestJob 'Saga' 'completed')
        $result.status | Should -Be 'saved'
        $result.message | Should -Be 'all done'
        $result.paths | Should -Be @('D:\x')
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 0 -Exactly
    }

    It 'starts a stopped torrent and reports it queued at its save path' {
        Add-DlFakeQBittorrent -Handler ($script:Http = Use-DlFakeHttp) -Torrent ([pscustomobject]@{ hash = ('b' * 40); name = 'Dune'; state = 'stoppedDL'; progress = 0.3; save_path = 'D:\TV' })
        $result = Invoke-Resume 'dune'
        $result.status | Should -Be 'queued'
        $result.torrentId | Should -Be 'bbbbbbbbbbbb'
        $result.destination | Should -Be 'D:\TV'
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -Be "start hashes=$('b' * 40)"
    }

    It 'changes nothing when several downloads match' {
        New-TestJob 'Show A' | Out-Null
        New-TestJob 'Show B' | Out-Null
        $result = Invoke-Resume 'show'
        $result.status | Should -Be 'listed'
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 0 -Exactly
    }

    It 'reports notFound for an unknown id' {
        (Invoke-Resume 'aaaaaaaaaaaa').status | Should -Be 'notFound'
    }
}
