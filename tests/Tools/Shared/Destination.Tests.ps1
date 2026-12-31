BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    # The drive registry answers from now on with -Pick as the folder, or with no drive.
    function script:Set-Registry {
        param([string]$Pick)
        $answer = @{ pick = $null }
        if ($Pick) { $answer.pick = @{ absPath = $Pick } }
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('^GET http://127\.0\.0\.1:9600/resolve\?media=', (New-DlFakeResponse -Json $answer))
    }
    function script:Find-Log {
        param([string]$Pattern)
        $log = Join-Path $script:Root 'dl.log'
        if (Test-Path -LiteralPath $log) { @(Get-Content -LiteralPath $log) -like $Pattern }
    }
}

Describe 'Resolve-DlDestination' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:HomeFolder = Join-Path $script:Root 'home'
        InModuleScope DlScripts -Parameters @{ Log = (Join-Path $script:Root 'dl.log') } { param($Log) Clear-DlConfigCache; Set-DlLogOption -Quiet:$true -FilePath $Log }
        Mock -ModuleName DlScripts Get-DlHomeDir { $script:HomeFolder }
        Set-Registry
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'registers its config defaults' {
        $defaults = InModuleScope DlScripts { @{ Registry = (Get-DlConfig -Section 'driveRegistry').url; Keys = @((Get-DlConfig -Section 'destinations').Keys) } }
        $defaults.Registry | Should -Be 'http://127.0.0.1:9600'
        $defaults.Keys | Should -Be @('anime_movie', 'anime_series', 'book', 'comic', 'download', 'game_pc', 'manga', 'movie', 'rom', 'tv')
    }

    It 'uses -Override first and never asks the registry' {
        $dest = Join-Path $script:Root 'chosen'
        $config = @{ destinations = @{ tv = (Join-Path $script:Root 'config-tv') } }
        Set-DlTestConfig $config
        $result = InModuleScope DlScripts -Parameters @{ Dest = $dest } { Resolve-DlDestination -Media tv -Override $Dest }
        $result | Should -Be $dest
        Test-Path -LiteralPath $dest -PathType Container | Should -BeFalse
        $script:Http.GetRequests().Count | Should -Be 0
    }

    It 'uses destinations.<media> from config before the registry' {
        $configured = Join-Path $script:Root 'config-tv'
        Set-DlTestConfig @{ destinations = @{ tv = $configured } }
        $result = InModuleScope DlScripts { Resolve-DlDestination -Media tv }
        $result | Should -Be $configured
        $script:Http.GetRequests().Count | Should -Be 0
    }

    It 'puts a download in the Downloads folder without asking the registry or warning' {
        $result = InModuleScope DlScripts { Resolve-DlDestination -Media download }
        $result | Should -Be (Join-Path $script:HomeFolder 'Downloads')
        $script:Http.GetRequests().Count | Should -Be 0
        Find-Log '*`[WARN`]*' | Should -BeNullOrEmpty
    }

    It 'lets --dest and config choose a download folder first' {
        $dest = Join-Path $script:Root 'chosen'
        (InModuleScope DlScripts -Parameters @{ Dest = $dest } { Resolve-DlDestination -Media download -Override $Dest }) | Should -Be $dest
        $configured = Join-Path $script:Root 'config-dl'
        Set-DlTestConfig @{ destinations = @{ download = $configured } }
        (InModuleScope DlScripts { Resolve-DlDestination -Media download }) | Should -Be $configured
        $script:Http.GetRequests().Count | Should -Be 0
    }

    It 'asks the registry at the configured URL when nothing else chooses' {
        $picked = Join-Path $script:Root 'registry-movies'
        Set-Registry $picked
        $result = InModuleScope DlScripts { Resolve-DlDestination -Media movie }
        $result | Should -Be $picked
        [string]$script:Http.GetRequests()[0].Uri | Should -Be 'http://127.0.0.1:9600/resolve?media=movie'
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
        @(Find-Log "*``[WARN``]*'$Media'*").Count | Should -Be 1
    }

    It 'logs the folder and where it came from' {
        $dest = Join-Path $script:Root 'chosen'
        $configured = Join-Path $script:Root 'config-comic'
        $picked = Join-Path $script:Root 'registry-comic'
        Set-DlTestConfig @{ destinations = @{ comic = $configured } }
        InModuleScope DlScripts -Parameters @{ Dest = $dest } { Resolve-DlDestination -Media comic -Override $Dest | Out-Null; Resolve-DlDestination -Media comic | Out-Null }
        @(Find-Log "*``[INFO``] Destination: $dest (--dest)").Count | Should -Be 1
        @(Find-Log "*``[INFO``] Destination: $configured (config destinations.comic)").Count | Should -Be 1
        Set-DlTestConfig @{}
        Set-Registry $picked
        InModuleScope DlScripts { Resolve-DlDestination -Media comic | Out-Null }
        @(Find-Log "*``[INFO``] Destination: $picked (drive registry)").Count | Should -Be 1
        Set-Registry
        InModuleScope DlScripts { Resolve-DlDestination -Media comic | Out-Null }
        @(Find-Log "*``[INFO``] Destination: $(Join-Path $script:HomeFolder 'Comics') (home fallback)").Count | Should -Be 1
    }

    It 'appends -SubPath to the chosen folder'  {
        $base = Join-Path $script:Root 'base'
        $result = InModuleScope DlScripts -Parameters @{ Base = $base } { Resolve-DlDestination -Media tv -Override $Base -SubPath 'Show (2020)' }
        $result | Should -Be (Join-Path $base 'Show (2020)')
    }

    It 'creates no folder, whether the choice is -Override, config, the registry or the home fallback' {
        $override = Join-Path $script:Root 'override'
        InModuleScope DlScripts -Parameters @{ Base = $override } { Resolve-DlDestination -Media tv -Override $Base } | Out-Null
        InModuleScope DlScripts { Resolve-DlDestination -Media movie } | Out-Null
        Test-Path -LiteralPath $override | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:HomeFolder 'Movies') | Should -BeFalse
    }

    It 'lets a registry error through' {
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('/resolve', (New-DlFakeResponse -Status 500))
        { InModuleScope DlScripts { Resolve-DlDestination -Media tv } } | Should -Throw '*500*'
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
        Set-Registry $path
        { InModuleScope DlScripts { Resolve-DlDestination -Media tv } } | Should -Throw "*not connected*$path*"
        Test-Path -LiteralPath $path | Should -BeFalse
    }
}
