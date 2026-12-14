BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Invoke-DlStatus' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'shows one job and the last 15 log lines' {
        $result = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'comics' -Title 'Saga' -Destination 'd' -Unit items -Total 4
            $job.message = 'halfway'
            Save-DlJob -Job $job
            Write-DlTextFile -Path (Get-DlJobLogPath -Id $job.id) -Content ((1..40 | ForEach-Object { "log $_" }) -join "`r`n")
            Invoke-DlStatus -Id $job.id
        }
        $result.status | Should -Be 'listed'
        $result.title | Should -Be 'Saga'
        $result.message | Should -Be 'halfway'
        @($result.items).Count | Should -Be 1
        $result.items[0].label | Should -Match '  comics  pending  0/4  Saga$'
        @($result.logTail).Count | Should -Be 15
        $result.logTail[0] | Should -Be 'log 26'
        $result.logTail[14] | Should -Be 'log 40'
    }

    It 'has an empty log tail when the job has no log yet' {
        $result = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'tv' -Title 'Show' -Destination 'd' -Unit items
            Invoke-DlStatus -Id $job.id
        }
        @($result.logTail).Count | Should -Be 0
    }

    It 'reports an unknown id as notFound' {
        $result = InModuleScope DlScripts { Invoke-DlStatus -Id '0123456789ab' }
        $result.status | Should -Be 'notFound'
        $result.message | Should -Be "No job with id '0123456789ab'."
    }

    It 'takes the id as its first positional argument' {
        $position = InModuleScope DlScripts { (Get-Command Invoke-DlStatus).Parameters['Id'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } | ForEach-Object { $_.Position } }
        $position | Should -Be 0
    }
}
