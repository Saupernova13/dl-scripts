# Tests for Tools/Rom/RomJob.ps1 - the job's steps, its starting state and the callbacks that report on it.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Set-RomStep' {
    It 'throws on a step that is not declared' {
        Mock -ModuleName DlScripts Update-DlJobProgress { }
        InModuleScope DlScripts {
            $job = [pscustomobject]@{ state = [pscustomobject]@{ step = 'downloading' } }
            { Set-RomStep -Job $job -Step 'unpacking' } | Should -Throw "Unknown rom job step 'unpacking'."
            $job.state.step | Should -Be 'downloading'
        }
        Should -Invoke -ModuleName DlScripts Update-DlJobProgress -Times 0
    }
}

Describe 'New-RomJobState' {
    It 'gives every job the common fields, which -Fields adds to and overrides' {
        InModuleScope DlScripts {
            $request = [pscustomobject]@{ Query = 'q'; Region = 'usa'; NoExtract = $false; NoSteam = $true }
            $state = New-RomJobState -Kind 'web' -Request $request -Platform 'psvita' -Fields @{ noExtract = $true; sourceUrl = 'u' }
            ($state.Keys | Sort-Object) -join ' ' | Should -Be 'build handoff installed kind manualNote noExtract noSteam platform query region sourceUrl step'
            $state.noExtract | Should -BeTrue
            $state.noSteam | Should -BeTrue
            $state.step | Should -Be 'downloading'
            $state.build | Should -Be ''
        }
    }
}

Describe 'Reporters' {
    # Called from the test's own scope, where no variable of the maker exists.
    It 'reports a step on the job it was made for' {
        Mock -ModuleName DlScripts Update-DlJobProgress { }
        $job = [pscustomobject]@{ state = [pscustomobject]@{ step = 'downloading' } }
        $report = InModuleScope DlScripts -Parameters @{ Job = $job } { New-RomStepReporter -Job $Job }
        & $report 'filing'
        $job.state.step | Should -Be 'filing'
        Should -Invoke -ModuleName DlScripts Update-DlJobProgress -Times 1 -Exactly -ParameterFilter { $Message -eq 'filing' }
    }

    # The real Update-DlJobProgress: a closure cannot invoke a Pester mock through a captured command.
    It 'reports progress on the job it was made for, offset by the earlier files' {
        $root = New-DlTestRoot
        try {
            $job = InModuleScope DlScripts -Parameters @{ Root = $root } {
                New-DlJob -Tool 'rom' -Title 'G' -Destination (Join-Path $Root 'ps2') -Unit bytes -State @{}
            }
            $report = InModuleScope DlScripts -Parameters @{ Job = $job } { New-RomProgressReporter -Job $Job -Offset 100 }
            & $report 5 20
            $job.progress.done | Should -Be 105
            $job.progress.total | Should -Be 120
            $job.progress.current | Should -BeNullOrEmpty
            & $report 6 20 'Game.iso'
            $job.progress.current | Should -Be 'Game.iso'
        } finally { Remove-DlTestRoot $root }
    }
}
