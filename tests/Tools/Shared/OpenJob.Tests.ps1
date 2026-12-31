BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    # Saves a job of the tool for the destination; -Status other than pending is written to the record.
    function script:New-Job {
        param([string]$Tool = 'tv', [string]$Destination = 'D1', $Items, [string]$Status = 'pending', [switch]$NoItems)
        InModuleScope DlScripts -Parameters @{ Tool = $Tool; Destination = $Destination; Items = $Items; Status = $Status; NoItems = [bool]$NoItems } {
            $state = if ($NoItems) { @{ kind = 'torrent' } } else { @{ items = @($Items | ForEach-Object { [pscustomobject]@{ id = $_[0]; status = $_[1] } }) } }
            $job = New-DlJob -Tool $Tool -Title "$Tool job" -Destination $Destination -Unit items -Total 1 -State $state
            $job.status = $Status
            Save-DlJob -Job $job
            $job.id
        }
    }
    function script:Split-It {
        param([long[]]$Wanted, [string]$Tool = 'tv', [string]$Destination = 'D1')
        InModuleScope DlScripts -Parameters @{ Wanted = $Wanted; Tool = $Tool; Destination = $Destination } {
            Split-DlJobItem -Tool $Tool -Destination $Destination -Key 'id' -Item @($Wanted | ForEach-Object { [pscustomobject]@{ id = $_ } })
        }
    }
}

Describe 'Split-DlJobItem' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'keeps the items no unfinished job has and names the job that has the others' {
        $id = New-Job -Items @(@(1, 'pending'), @(2, 'running'))
        $split = Split-It 2, 3
        @($split.Free.id) | Should -Be @(3)
        $split.Job.id | Should -Be $id
    }

    It 'has no job when every item is free' {
        New-Job -Items @(, @(1, 'pending')) | Out-Null
        $split = Split-It 5, 6
        @($split.Free.id) | Should -Be @(5, 6)
        $split.Job | Should -BeNullOrEmpty
    }

    It 'treats a done item as free again' {
        New-Job -Items @(@(1, 'done'), @(2, 'pending')) | Out-Null
        @((Split-It 1, 2).Free.id) | Should -Be @(1)
    }

    It 'does not count a failed or completed job' -TestCases @(@{ Status = 'failed' }, @{ Status = 'completed' }) {
        New-Job -Items @(, @(1, 'pending')) -Status $Status | Out-Null
        @((Split-It 1).Free.id) | Should -Be @(1)
    }

    It 'does not count a job of another tool or another destination' {
        New-Job -Tool 'manga' -Items @(, @(1, 'pending')) | Out-Null
        New-Job -Destination 'D2' -Items @(, @(1, 'pending')) | Out-Null
        @((Split-It 1).Free.id) | Should -Be @(1)
    }

    It 'continues a paused job but does not start a live one again' {
        $paused = New-Job -Items @(, @(1, 'pending')) -Status paused
        (Split-It 1).Job.id | Should -Be $paused
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly -ParameterFilter { $Name -eq $paused }
        (Split-It 1) | Out-Null
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly -ParameterFilter { $Name -eq $paused }
    }

    It 'skips a job whose state has no items without an error' {
        New-Job -NoItems | Out-Null
        $id = New-Job -Items @(, @(1, 'pending'))
        (Split-It 1).Job.id | Should -Be $id
    }

    It 'joins every job that owns a wanted item' {
        $a = New-Job -Items @(, @(1, 'pending')) -Status paused
        $b = New-Job -Items @(, @(2, 'pending')) -Status paused
        $split = Split-It 1, 2, 3
        @($split.Free.id) | Should -Be @(3)
        $split.Job.id | Should -BeIn @($a, $b)
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 2 -Exactly
    }
}
