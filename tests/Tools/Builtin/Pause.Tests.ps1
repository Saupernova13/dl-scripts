BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-TestJob {
        param([string]$Title, [string]$Status = 'running', [int]$ProcessId = 0)
        InModuleScope DlScripts -Parameters @{ Title = $Title; Status = $Status; ProcessId = $ProcessId } {
            $job = New-DlJob -Tool 'comics' -Title $Title -Destination 'D:\x' -Unit items -Total 4
            $job.status = $Status
            $job.pid = $ProcessId
            Save-DlJob -Job $job
            $job.id
        }
    }
    function script:Invoke-Pause {
        param([string]$Query)
        InModuleScope DlScripts -Parameters @{ Query = $Query } { Invoke-DlPause -Query $Query }
    }
    function script:Get-TestJobStatus {
        param([string]$Id)
        InModuleScope DlScripts -Parameters @{ Id = $Id } { (Get-DlJobRecord -Id $Id).status }
    }
}

Describe 'Invoke-DlPause' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-DlProcessStartTime { [datetime]::UtcNow.AddMinutes(-11) }
        Mock -ModuleName DlScripts Stop-DlProcessTree { }
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' } }
        $script:Http = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Http
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is a visible command taking the query as its first positional argument' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'pause').Hidden }) | Should -BeFalse
        $binding = InModuleScope DlScripts { (Get-Command Invoke-DlPause).Parameters['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $binding.Position | Should -Be 0
        $binding.ValueFromRemainingArguments | Should -BeTrue
    }

    It 'pauses a running job by id' {
        $id = New-TestJob 'Saga' 'running' 4242
        $result = Invoke-Pause $id
        $result.status | Should -Be 'paused'
        $result.jobId | Should -Be $id
        $result.title | Should -Be 'Saga'
        $result.destination | Should -Be 'D:\x'
        Get-TestJobStatus $id | Should -Be 'paused'
        Should -Invoke -ModuleName DlScripts Stop-DlProcessTree -Times 1 -Exactly -ParameterFilter { $ProcessId -eq 4242 -and $CommandText -eq $id }
    }

    It 'says paused again for a paused job without touching it' {
        $result = Invoke-Pause (New-TestJob 'Saga' 'paused')
        $result.status | Should -Be 'paused'
        $result.message | Should -Be 'Already paused.'
    }

    It 'says upToDate for a completed or failed job' -TestCases @(@{ Status = 'completed' }, @{ Status = 'failed' }) {
        $id = New-TestJob 'Saga' $Status
        $result = Invoke-Pause $id
        $result.status | Should -Be 'upToDate'
        $result.message | Should -BeLike "Not running*$Status*"
        Get-TestJobStatus $id | Should -Be $Status
    }

    It 'says upToDate when the job finished before it could be paused' {
        $id = New-TestJob 'Saga' 'running' 4242
        Mock -ModuleName DlScripts Stop-DlProcessTree {
            & (Get-Module DlScripts) { param($Id) Complete-DlJob -Job (Get-DlJobRecord -Id $Id) -Status completed -Message 'done' } $CommandText
        }
        (Invoke-Pause $id).status | Should -Be 'upToDate'
        Get-TestJobStatus $id | Should -Be 'completed'
    }

    It 'stops a torrent in qBittorrent, even a finished one that is seeding' {
        Add-DlFakeQBittorrent -Handler ($script:Http = Use-DlFakeHttp) -Torrent ([pscustomobject]@{ hash = ('a' * 40); name = 'Dune'; state = 'uploading'; progress = 1; save_path = 'D:\TV' })
        $result = Invoke-Pause 'aaaaaaaaaaaa'
        $result.status | Should -Be 'paused'
        $result.torrentId | Should -Be 'aaaaaaaaaaaa'
        $result.destination | Should -Be 'D:\TV'
        Get-DlFakeQBittorrentChange -Handler $script:Http | Should -Be "stop hashes=$('a' * 40)"
    }

    It 'changes nothing when several downloads match' {
        $first = New-TestJob 'Show A'
        $second = New-TestJob 'Show B'
        $result = Invoke-Pause 'show'
        $result.status | Should -Be 'listed'
        $result.message | Should -Be '2 downloads match. Nothing was changed. Use an id: dl pause <id>'
        Get-TestJobStatus $first | Should -Be 'running'
        Get-TestJobStatus $second | Should -Be 'running'
    }

    It 'pauses the only active one of several matches' {
        $active = New-TestJob 'Show A'
        New-TestJob 'Show B' 'paused' | Out-Null
        (Invoke-Pause 'show').jobId | Should -Be $active
    }

    It 'reports notFound' {
        (Invoke-Pause 'nothing like this').status | Should -Be 'notFound'
    }
}
