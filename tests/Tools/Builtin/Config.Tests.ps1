BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Invoke-DlConfig' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'lists every setting with its value and source' {
        New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), '{ "jobs": { "keepDays": 30 } }')
        $result = InModuleScope DlScripts { Invoke-DlConfig }
        $result.status | Should -Be 'listed'
        ($result.items | Where-Object { $_.Key -eq 'jobs.keepDays' }).label | Should -Be 'jobs.keepDays = 30 (file)'
        ($result.items | Where-Object { $_.Key -eq 'driveRegistry.url' }).label | Should -Be 'driveRegistry.url = http://127.0.0.1:9600 (default)'
        ($result.items | Where-Object { $_.Key -eq 'destinations.tv' }).label | Should -Be 'destinations.tv = (unset) (default)'
    }

    It 'writes a starter file with --init and reports its path' {
        $result = InModuleScope DlScripts { Invoke-DlConfig -Init }
        $result.status | Should -Be 'saved'
        $expected = Join-Path $env:DL_CONFIG_HOME 'config.json'
        $result.paths | Should -Be @($expected)
        Test-Path -LiteralPath $expected | Should -BeTrue
    }

    It 'refuses to overwrite without --force and overwrites with it' {
        InModuleScope DlScripts { Invoke-DlConfig -Init | Out-Null }
        { InModuleScope DlScripts { Invoke-DlConfig -Init } } | Should -Throw '*already exists*'
        (InModuleScope DlScripts { Invoke-DlConfig -Init -Force }).status | Should -Be 'saved'
    }
}
