BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Resolve-DlDestination' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:HomeFolder = Join-Path $script:Root 'home'
        InModuleScope DlScripts { Clear-DlConfigCache }
        Mock -ModuleName DlScripts Write-DlLog { }
        Mock -ModuleName DlScripts Get-DlHomeDir { $script:HomeFolder }
        Mock -ModuleName DlScripts Get-DriveRegistryPath { $null }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'registers its config defaults' {
        $defaults = InModuleScope DlScripts { @{ Registry = (Get-DlConfig -Section 'driveRegistry').url; Keys = @((Get-DlConfig -Section 'destinations').Keys) } }
        $defaults.Registry | Should -Be 'http://127.0.0.1:9600'
        $defaults.Keys | Should -Be @('anime_movie', 'anime_series', 'book', 'comic', 'download', 'game_pc', 'manga', 'movie', 'rom', 'tv')
    }

    It 'uses -Override first and never asks the registry' {
        $dest = Join-Path $script:Root 'chosen'
        $config = @{ destinations = @{ tv = (Join-Path $script:Root 'config-tv') } }
        New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), ($config | ConvertTo-Json))
        $result = InModuleScope DlScripts -Parameters @{ Dest = $dest } { Resolve-DlDestination -Media tv -Override $Dest }
        $result | Should -Be $dest
        Test-Path -LiteralPath $dest -PathType Container | Should -BeFalse
        Should -Invoke -ModuleName DlScripts Get-DriveRegistryPath -Times 0 -Exactly
    }

    It 'uses destinations.<media> from config before the registry' {
        $configured = Join-Path $script:Root 'config-tv'
        New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), (@{ destinations = @{ tv = $configured } } | ConvertTo-Json))
        InModuleScope DlScripts { Clear-DlConfigCache }
        $result = InModuleScope DlScripts { Resolve-DlDestination -Media tv }
        $result | Should -Be $configured
        Should -Invoke -ModuleName DlScripts Get-DriveRegistryPath -Times 0 -Exactly
    }

    It 'puts a download in the Downloads folder without asking the registry or warning' {
        $result = InModuleScope DlScripts { Resolve-DlDestination -Media download }
        $result | Should -Be (Join-Path $script:HomeFolder 'Downloads')
        Should -Invoke -ModuleName DlScripts Get-DriveRegistryPath -Times 0 -Exactly
        Should -Invoke -ModuleName DlScripts Write-DlLog -Times 0 -Exactly -ParameterFilter { $Level -eq 'WARN' }
    }

    It 'lets --dest and config choose a download folder first' {
        $dest = Join-Path $script:Root 'chosen'
        (InModuleScope DlScripts -Parameters @{ Dest = $dest } { Resolve-DlDestination -Media download -Override $Dest }) | Should -Be $dest
        $configured = Join-Path $script:Root 'config-dl'
        New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), (@{ destinations = @{ download = $configured } } | ConvertTo-Json))
        InModuleScope DlScripts { Clear-DlConfigCache }
        (InModuleScope DlScripts { Resolve-DlDestination -Media download }) | Should -Be $configured
        Should -Invoke -ModuleName DlScripts Get-DriveRegistryPath -Times 0 -Exactly
    }

    It 'asks the registry at the configured URL when nothing else chooses' {
        $picked = Join-Path $script:Root 'registry-movies'
        Mock -ModuleName DlScripts Get-DriveRegistryPath { $picked }
        $result = InModuleScope DlScripts { Resolve-DlDestination -Media movie }
        $result | Should -Be $picked
        Should -Invoke -ModuleName DlScripts Get-DriveRegistryPath -ParameterFilter { $BaseUrl -eq 'http://127.0.0.1:9600' -and $Media -eq 'movie' } -Times 1 -Exactly
    }

    It 'falls back to a folder under home with a warning' -TestCases @(
        @{ Media = 'tv'; Parts = @('TV') }
        @{ Media = 'movie'; Parts = @('Movies') }
        @{ Media = 'anime_series'; Parts = @('Anime', 'Series') }
        @{ Media = 'anime_movie'; Parts = @('Anime', 'Movies') }
        @{ Media = 'game_pc'; Parts = @('Games') }
        @{ Media = 'rom'; Parts = @('Emulation', 'roms') }
        @{ Media = 'book'; Parts = @('Books') }
        @{ Media = 'manga'; Parts = @('Manga') }
        @{ Media = 'comic'; Parts = @('Comics') }
    ) {
        $expected = $script:HomeFolder
        foreach ($part in $Parts) { $expected = Join-Path $expected $part }
        $result = InModuleScope DlScripts -Parameters @{ Media = $Media } { Resolve-DlDestination -Media $Media }
        $result | Should -Be $expected
        Test-Path -LiteralPath $expected -PathType Container | Should -BeFalse
        Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'WARN' -and $Message -like "*'$Media'*" } -Times 1 -Exactly
    }

    It 'logs the folder and where it came from' {
        $dest = Join-Path $script:Root 'chosen'
        $configured = Join-Path $script:Root 'config-comic'
        $picked = Join-Path $script:Root 'registry-comic'
        New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), (@{ destinations = @{ comic = $configured } } | ConvertTo-Json))
        InModuleScope DlScripts { Clear-DlConfigCache }
        InModuleScope DlScripts -Parameters @{ Dest = $dest } { Resolve-DlDestination -Media comic -Override $Dest | Out-Null; Resolve-DlDestination -Media comic | Out-Null }
        Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'INFO' -and $Message -eq "Destination: $dest (--dest)" } -Times 1 -Exactly
        Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'INFO' -and $Message -eq "Destination: $configured (config destinations.comic)" } -Times 1 -Exactly
        [System.IO.File]::Delete((Join-Path $env:DL_CONFIG_HOME 'config.json'))
        InModuleScope DlScripts { Clear-DlConfigCache }
        Mock -ModuleName DlScripts Get-DriveRegistryPath { $picked }
        InModuleScope DlScripts { Resolve-DlDestination -Media comic | Out-Null }
        Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'INFO' -and $Message -eq "Destination: $picked (drive registry)" } -Times 1 -Exactly
        Mock -ModuleName DlScripts Get-DriveRegistryPath { $null }
        InModuleScope DlScripts { Resolve-DlDestination -Media comic | Out-Null }
        Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'INFO' -and $Message -eq "Destination: $(Join-Path $script:HomeFolder 'Comics') (home fallback)" } -Times 1 -Exactly
    }

    It 'appends -SubPath to the chosen folder'  {
        $base = Join-Path $script:Root 'base'
        $result = InModuleScope DlScripts -Parameters @{ Base = $base } { Resolve-DlDestination -Media tv -Override $Base -SubPath 'Show (2020)' }
        $result | Should -Be (Join-Path $base 'Show (2020)')
    }

    It 'creates no folder, whether the choice is -Override, config, the registry or the home fallback' {
        $override = Join-Path $script:Root 'override'
        InModuleScope DlScripts -Parameters @{ Base = $override } { Resolve-DlDestination -Media tv -Override $Base } | Out-Null
        Mock -ModuleName DlScripts Get-DriveRegistryPath { $null }
        InModuleScope DlScripts { Resolve-DlDestination -Media movie } | Out-Null
        Test-Path -LiteralPath $override | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:HomeFolder 'Movies') | Should -BeFalse
    }

    It 'lets a registry error through' {
        Mock -ModuleName DlScripts Get-DriveRegistryPath { throw 'registry exploded' }
        { InModuleScope DlScripts { Resolve-DlDestination -Media tv } } | Should -Throw '*registry exploded*'
    }

    It 'rejects a media type outside the registry vocabulary' {
        { InModuleScope DlScripts { Resolve-DlDestination -Media 'podcast' } } | Should -Throw
    }

    It 'throws naming the path when the drive is not connected' {
        $dead = $null
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
            $dead = 'Z', 'Y', 'X', 'W', 'V', 'U', 'T' | Where-Object { -not (Test-Path -LiteralPath "${_}:\") } | Select-Object -First 1
        }
        if (-not $dead) {
            Set-ItResult -Skipped -Because 'drive letters exist only on Windows, and every candidate letter is in use'
            return
        }
        $path = "${dead}:\Media"
        { InModuleScope DlScripts -Parameters @{ Dead = $path } { Resolve-DlDestination -Media tv -Override $Dead } } | Should -Throw "*not connected*$path*"
        Mock -ModuleName DlScripts Get-DriveRegistryPath { $path }
        { InModuleScope DlScripts { Resolve-DlDestination -Media tv } } | Should -Throw "*not connected*$path*"
        Test-Path -LiteralPath $path | Should -BeFalse
    }
}
