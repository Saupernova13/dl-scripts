BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Invoke-DlJobs' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is registered as a visible command' {
        $command = InModuleScope DlScripts { Get-DlCommand -Name 'jobs' }
        $command.Function | Should -Be 'Invoke-DlJobs'
        $command.Hidden | Should -BeFalse
    }

    It 'lists no jobs as a listed result with an empty array' {
        $result = InModuleScope DlScripts { Invoke-DlJobs }
        $result.status | Should -Be 'listed'
        $result.message | Should -Be 'No jobs.'
        @($result.items).Count | Should -Be 0
    }

    It 'lists jobs newest first with a label of id, tool, status, progress and title' {
        $result = InModuleScope DlScripts {
            $bytes = New-DlJob -Tool 'comics' -Title 'Saga' -Destination 'd' -Unit bytes -Total 200
            $bytes.progress.done = 50
            Save-DlJob -Job $bytes
            Start-Sleep -Milliseconds 20
            $items = New-DlJob -Tool 'manga' -Title 'Berserk' -Destination 'd' -Unit items -Total 10
            $items.progress.done = 3
            Save-DlJob -Job $items
            Start-Sleep -Milliseconds 20
            $unknown = New-DlJob -Tool 'tv' -Title 'Show' -Destination 'd' -Unit bytes
            Invoke-DlJobs
        }
        $result.message | Should -Be '3 jobs'
        @($result.items | ForEach-Object { $_.tool }) | Should -Be @('tv', 'manga', 'comics')
        $result.items[0].label | Should -Match '^[0-9a-f]{12}  tv  pending  -  Show$'
        $result.items[1].label | Should -Match '^[0-9a-f]{12}  manga  pending  3/10  Berserk$'
        $result.items[2].label | Should -Match '^[0-9a-f]{12}  comics  pending  25%  Saga$'
        $result.items[0].effectiveStatus | Should -Be 'pending'
    }

    It 'shows a job whose worker died as orphaned' {
        Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
        $result = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'tv' -Title 'Dead' -Destination 'd' -Unit items
            $job.status = 'running'
            $job.pid = 4242
            $job.startedAt = Format-DlTimestamp -Date ([datetime]::UtcNow)
            Save-DlJob -Job $job
            Invoke-DlJobs
        }
        $result.items[0].effectiveStatus | Should -Be 'orphaned'
        $result.items[0].label | Should -BeLike '*  orphaned  *'
    }
}
