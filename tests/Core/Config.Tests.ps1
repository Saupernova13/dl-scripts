BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    InModuleScope DlScripts {
        Register-DlConfigDefaults -Section 'cfgtest' -Values @{ keepDays = 7; other = 'x' }
    }
}

Describe 'Config' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Log = Join-Path $script:Root 'dl.log'
        InModuleScope DlScripts -Parameters @{ Log = $script:Log } {
            param($Log)
            Clear-DlConfigCache
            Set-DlLogOption -Quiet:$true -FilePath $Log
        }
        $script:ConfigFile = Join-Path (Join-Path $script:Root 'config') 'config.json'
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Remove-DlTestRoot -Root $script:Root
    }

    It 'returns the registered defaults when there is no file, and writes nothing' {
        $values = InModuleScope DlScripts { Get-DlConfig -Section 'cfgtest' }
        $values.keepDays | Should -Be 7
        Test-Path -LiteralPath $script:ConfigFile | Should -BeFalse
    }

    It 'lays the file over the defaults and reports each value source' {
        New-Item -ItemType Directory -Path (Split-Path $script:ConfigFile) -Force | Out-Null
        [System.IO.File]::WriteAllText($script:ConfigFile, '{ "cfgtest": { "keepDays": 30 } }')
        $rows = InModuleScope DlScripts { @(Get-DlConfigReport) }
        $row = $rows | Where-Object { $_.Key -eq 'cfgtest.keepDays' }
        $row.Value | Should -Be 30
        $row.Source | Should -Be 'file'
        ($rows | Where-Object { $_.Key -eq 'cfgtest.other' }).Source | Should -Be 'default'
    }

    It 'warns about an unknown section and an unknown key and ignores both' {
        New-Item -ItemType Directory -Path (Split-Path $script:ConfigFile) -Force | Out-Null
        [System.IO.File]::WriteAllText($script:ConfigFile, '{ "nosuch": { "a": 1 }, "cfgtest": { "typo": 2, "keepDays": 3 } }')
        $values = InModuleScope DlScripts { Get-DlConfig -Section 'cfgtest' }
        $values.keepDays | Should -Be 3
        $values.Contains('typo') | Should -BeFalse
        $log = @(Get-Content -LiteralPath $script:Log)
        @($log -like "*``[WARN``]*unknown section 'nosuch'*").Count | Should -Be 1
        @($log -like "*``[WARN``]*unknown key 'cfgtest.typo'*").Count | Should -Be 1
    }

    It 'throws naming the file when it does not parse' {
        New-Item -ItemType Directory -Path (Split-Path $script:ConfigFile) -Force | Out-Null
        [System.IO.File]::WriteAllText($script:ConfigFile, '{ not json')
        { InModuleScope DlScripts { Get-DlConfig } } | Should -Throw "*config.json*could not be parsed*"
    }

    It 'throws on an unknown section request' {
        { InModuleScope DlScripts { Get-DlConfig -Section 'nosuch' } } | Should -Throw "*Unknown config section 'nosuch'*"
    }

    It 'caches the result until the cache is cleared' {
        InModuleScope DlScripts { Get-DlConfig | Out-Null }
        New-Item -ItemType Directory -Path (Split-Path $script:ConfigFile) -Force | Out-Null
        [System.IO.File]::WriteAllText($script:ConfigFile, '{ "cfgtest": { "keepDays": 99 } }')
        (InModuleScope DlScripts { (Get-DlConfig -Section 'cfgtest').keepDays }) | Should -Be 7
        (InModuleScope DlScripts { Clear-DlConfigCache; (Get-DlConfig -Section 'cfgtest').keepDays }) | Should -Be 99
    }

    It 'writes a starter file with every default, UTF-8 without BOM, and refuses to overwrite' {
        $path = InModuleScope DlScripts { New-DlConfigFile }
        $path | Should -Be $script:ConfigFile
        [System.IO.File]::ReadAllBytes($path)[0] | Should -Not -Be 0xEF
        $parsed = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
        $parsed.cfgtest.keepDays | Should -Be 7
        { InModuleScope DlScripts { New-DlConfigFile } } | Should -Throw "*already exists*"
        { InModuleScope DlScripts { New-DlConfigFile -Force } } | Should -Not -Throw
    }
}
