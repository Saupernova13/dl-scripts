BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Platform roots' {
    BeforeEach {
        $script:Root = New-DlTestRoot
    }
    AfterEach {
        $env:XDG_CONFIG_HOME = $null
        $env:XDG_DATA_HOME = $null
        Remove-DlTestRoot -Root $script:Root
    }

    It 'uses DL_CONFIG_HOME and DL_DATA_HOME and creates them' {
        $roots = InModuleScope DlScripts { @{ Config = Get-DlConfigRoot; Data = Get-DlDataRoot } }
        $roots.Config | Should -Be (Join-Path $script:Root 'config')
        $roots.Data | Should -Be (Join-Path $script:Root 'data')
        Test-Path -LiteralPath $roots.Config -PathType Container | Should -BeTrue
        Test-Path -LiteralPath $roots.Data -PathType Container | Should -BeTrue
    }

    It 'falls back to the XDG folders on Linux' {
        $env:DL_CONFIG_HOME = $null
        $env:DL_DATA_HOME = $null
        $env:XDG_CONFIG_HOME = Join-Path $script:Root 'xdg-config'
        $env:XDG_DATA_HOME = Join-Path $script:Root 'xdg-data'
        Mock -ModuleName DlScripts Test-DlWindows { $false }
        $roots = InModuleScope DlScripts { @{ Config = Get-DlConfigRoot; Data = Get-DlDataRoot } }
        $roots.Config | Should -Be (Join-Path (Join-Path $script:Root 'xdg-config') 'dlScripts')
        $roots.Data | Should -Be (Join-Path (Join-Path $script:Root 'xdg-data') 'dlScripts')
    }

    It 'falls back to folders under home when XDG is unset on Linux' {
        $env:DL_CONFIG_HOME = $null
        $env:DL_DATA_HOME = $null
        $fakeHome = Join-Path $script:Root 'home'
        Mock -ModuleName DlScripts Test-DlWindows { $false }
        Mock -ModuleName DlScripts Get-DlHomeDir { $fakeHome }
        $roots = InModuleScope DlScripts { @{ Config = Get-DlConfigRoot; Data = Get-DlDataRoot } }
        $roots.Config | Should -Be (Join-Path (Join-Path $fakeHome '.config') 'dlScripts')
        $roots.Data | Should -Be (Join-Path (Join-Path (Join-Path $fakeHome '.local') 'share') 'dlScripts')
    }

    It 'reports Windows from the platform, not from a variable' {
        (InModuleScope DlScripts { Test-DlWindows }) | Should -Be ([Environment]::OSVersion.Platform -eq 'Win32NT')
    }
}
