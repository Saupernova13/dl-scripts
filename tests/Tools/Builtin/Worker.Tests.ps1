BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    InModuleScope DlScripts {
        function script:Invoke-WorkerTestOk { param($Job) @{ Status = 'completed'; Message = 'finished it' } }
        function script:Invoke-WorkerTestFail { param($Job) @{ Status = 'failed'; Message = 'could not' } }
        Register-DlCommand -Name 'worker-ok' -Function 'F' -Summary 's' -Worker 'Invoke-WorkerTestOk'
        Register-DlCommand -Name 'worker-fail' -Function 'F' -Summary 's' -Worker 'Invoke-WorkerTestFail'
    }
}

Describe 'Invoke-DlWorker' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is registered as a hidden command' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'worker').Hidden }) | Should -BeTrue
    }

    It 'returns saved with the destination when the worker completes' {
        $result = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'worker-ok' -Title 'Saga' -Destination 'D:\Comics\Saga' -Unit items
            Invoke-DlWorker -Id $job.id
        }
        $result.status | Should -Be 'saved'
        $result.title | Should -Be 'Saga'
        $result.message | Should -Be 'finished it'
        $result.paths | Should -Be @('D:\Comics\Saga')
        $result.jobId | Should -Match '^[0-9a-f]{12}$'
    }

    It 'returns failed with the error when the worker fails' {
        $result = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'worker-fail' -Title 'Saga' -Destination 'd' -Unit items
            Invoke-DlWorker -Id $job.id
        }
        $result.status | Should -Be 'failed'
        $result.error | Should -Be 'could not'
    }

    It 'returns notFound for an unknown job' {
        (InModuleScope DlScripts { Invoke-DlWorker -Id 'aaaaaaaaaaaa' }).status | Should -Be 'notFound'
    }

    It 'returns paused for a paused job and does not run its worker' {
        $result = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'worker-ok' -Title 'Saga' -Destination 'd' -Unit items
            $job.status = 'paused'
            $job.message = 'Paused'
            Save-DlJob -Job $job
            Invoke-DlWorker -Id $job.id
        }
        $result.status | Should -Be 'paused'
        $result.jobId | Should -Match '^[0-9a-f]{12}$'
        (InModuleScope DlScripts -Parameters @{ Id = $result.jobId } { (Get-DlJobRecord -Id $Id).status }) | Should -Be 'paused'
    }
}
