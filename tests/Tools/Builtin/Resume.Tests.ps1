BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    InModuleScope DlScripts {
        function script:Invoke-ResumeTestOk { param($Job) @{ Status = 'completed'; Message = 'finished it' } }
        function script:Invoke-ResumeTestFail { param($Job) @{ Status = 'failed'; Message = 'could not' } }
        Register-DlCommand -Name 'resume-ok' -Function 'F' -Summary 's' -Worker 'Invoke-ResumeTestOk'
        Register-DlCommand -Name 'resume-fail' -Function 'F' -Summary 's' -Worker 'Invoke-ResumeTestFail'
    }
}

Describe 'Invoke-DlResume' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is registered as a hidden command' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'resume').Hidden }) | Should -BeTrue
    }

    It 'returns saved with the destination when the worker completes' {
        $result = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'resume-ok' -Title 'Saga' -Destination 'D:\Comics\Saga' -Unit items
            Invoke-DlResume -Id $job.id
        }
        $result.status | Should -Be 'saved'
        $result.title | Should -Be 'Saga'
        $result.message | Should -Be 'finished it'
        $result.paths | Should -Be @('D:\Comics\Saga')
        $result.jobId | Should -Match '^[0-9a-f]{12}$'
    }

    It 'returns failed with the error when the worker fails' {
        $result = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'resume-fail' -Title 'Saga' -Destination 'd' -Unit items
            Invoke-DlResume -Id $job.id
        }
        $result.status | Should -Be 'failed'
        $result.error | Should -Be 'could not'
    }

    It 'returns notFound for an unknown job' {
        (InModuleScope DlScripts { Invoke-DlResume -Id 'aaaaaaaaaaaa' }).status | Should -Be 'notFound'
    }
}
