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
