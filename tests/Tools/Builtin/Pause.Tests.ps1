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
    function script:Invoke-Pause {
        param([string]$Query)
        InModuleScope DlScripts -Parameters @{ Query = $Query } { Invoke-DlPause -Query $Query }
    }
}

Describe 'Invoke-DlPause' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Get-DlProcessStartTime { [datetime]::UtcNow.AddMinutes(-11) }
        Mock -ModuleName DlScripts Get-DlQBittorrentUrl { 'http://qbit' }
        $script:Torrents = @()
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { $script:Torrents }
        Mock -ModuleName DlScripts Stop-QBittorrentTorrent { }
        Mock -ModuleName DlScripts Suspend-DlJob { [pscustomobject]@{ status = 'paused' } }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is a visible command taking the query as its first positional argument' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'pause').Hidden }) | Should -BeFalse
        $binding = InModuleScope DlScripts { (Get-Command Invoke-DlPause).Parameters['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $binding.Position | Should -Be 0
        $binding.ValueFromRemainingArguments | Should -BeTrue
    }

    It 'pauses a running job by id' {
        $id = New-TestJob 'Saga'
        $result = Invoke-Pause $id
        $result.status | Should -Be 'paused'
        $result.jobId | Should -Be $id
        $result.title | Should -Be 'Saga'
        $result.destination | Should -Be 'D:\x'
        Should -Invoke -ModuleName DlScripts Suspend-DlJob -Times 1 -Exactly -ParameterFilter { $Id -eq $id }
    }

    It 'says paused again for a paused job without touching it' {
        $result = Invoke-Pause (New-TestJob 'Saga' 'paused')
        $result.status | Should -Be 'paused'
        $result.message | Should -Be 'Already paused.'
        Should -Invoke -ModuleName DlScripts Suspend-DlJob -Times 0 -Exactly
    }

    It 'says upToDate for a completed or failed job' -TestCases @(@{ Status = 'completed' }, @{ Status = 'failed' }) {
        $result = Invoke-Pause (New-TestJob 'Saga' $Status)
        $result.status | Should -Be 'upToDate'
        $result.message | Should -BeLike "Not running*$Status*"
        Should -Invoke -ModuleName DlScripts Suspend-DlJob -Times 0 -Exactly
    }

    It 'says upToDate when the job finished before it could be paused' {
        Mock -ModuleName DlScripts Suspend-DlJob { [pscustomobject]@{ status = 'completed' } }
        (Invoke-Pause (New-TestJob 'Saga')).status | Should -Be 'upToDate'
    }

    It 'stops a torrent in qBittorrent, even a finished one that is seeding' {
        $script:Torrents = @([pscustomobject]@{ hash = ('a' * 40); name = 'Dune'; state = 'uploading'; progress = 1; save_path = 'D:\TV' })
        $result = Invoke-Pause 'aaaaaaaaaaaa'
        $result.status | Should -Be 'paused'
        $result.torrentId | Should -Be 'aaaaaaaaaaaa'
        $result.destination | Should -Be 'D:\TV'
        Should -Invoke -ModuleName DlScripts Stop-QBittorrentTorrent -Times 1 -Exactly -ParameterFilter { $Hash -eq ('a' * 40) -and $BaseUrl -eq 'http://qbit' }
    }

    It 'changes nothing when several downloads match' {
        New-TestJob 'Show A' | Out-Null
        New-TestJob 'Show B' | Out-Null
        $result = Invoke-Pause 'show'
        $result.status | Should -Be 'listed'
        $result.message | Should -Be '2 downloads match. Nothing was changed. Use an id: dl pause <id>'
        Should -Invoke -ModuleName DlScripts Suspend-DlJob -Times 0 -Exactly
        Should -Invoke -ModuleName DlScripts Stop-QBittorrentTorrent -Times 0 -Exactly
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
