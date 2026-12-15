BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Folder {
        param([string]$Name, [switch]$Anime)
        InModuleScope DlScripts -Parameters @{ Name = $Name; Anime = $Anime; Root = $TestDrive } {
            Invoke-DlEpisodeFolder -ReleaseName $Name -Root $Root -Anime:$Anime
        }
    }
}

Describe 'Invoke-DlEpisodeFolder' {
    It 'files a TV episode under <Show>\Season NN' {
        $result = Get-Folder 'Some.Show.S01E02.720p.WEB.h264-GRP'
        $result.status | Should -Be 'listed'
        @($result.paths).Count | Should -Be 1
        $result.paths[0] | Should -Be (Join-Path (Join-Path $TestDrive 'Some Show') 'Season 01')
        $result.message | Should -BeLike '*Season 01'
    }

    It 'reuses an existing show folder that carries a year' {
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'Abbott Elementary (2021)') -Force | Out-Null
        $result = Get-Folder 'Abbott.Elementary.S04E05.1080p.WEB.h264-ETHEL'
        $result.paths[0] | Should -Be (Join-Path (Join-Path $TestDrive 'Abbott Elementary (2021)') 'Season 04')
    }

    It 'files a complete series directly under the show folder' {
        (Get-Folder 'Breaking Bad S01-S05 720p Bluray x265-BMF').paths[0] | Should -Be (Join-Path $TestDrive 'Breaking Bad')
    }

    It 'files anime under the show folder with no season folder' {
        $result = Get-Folder '[Group] Some Anime - 05 [1080p].mkv' -Anime
        $result.status | Should -Be 'listed'
        $result.paths[0] | Should -Be (Join-Path $TestDrive 'Some Anime')
    }

    It 'reports notFound when no show name can be read' {
        $result = Get-Folder 'S01E01 1080p'
        $result.status | Should -Be 'notFound'
        $result.PSObject.Properties.Name | Should -Not -Contain 'paths'
    }

    It 'creates nothing' {
        Get-Folder 'Brand.New.Show.S02E03.720p' | Out-Null
        Test-Path -LiteralPath (Join-Path $TestDrive 'Brand New Show') | Should -BeFalse
    }
}

Describe 'dl episode-folder through the CLI' {
    BeforeEach { Mock -ModuleName DlScripts Test-DlStderrInteractive { $false } }

    It 'prints exactly one JSON line with status and paths' {
        $run = Invoke-DlCliCaptured -Arguments @('episode-folder', 'Some.Show.S01E02.720p', '--root', $TestDrive, '--json')
        $run.ExitCode | Should -Be 0
        @($run.StdOut -split "\r?\n" | Where-Object { $_ }).Count | Should -Be 1
        $parsed = $run.StdOut | ConvertFrom-Json
        $parsed.status | Should -Be 'listed'
        $parsed.paths[0] | Should -Be (Join-Path (Join-Path $TestDrive 'Some Show') 'Season 01')
    }

    It 'exits 2 with notFound for an unreadable name' {
        $run = Invoke-DlCliCaptured -Arguments @('episode-folder', 'S01E01', '--root', $TestDrive, '--json')
        $run.ExitCode | Should -Be 2
        ($run.StdOut | ConvertFrom-Json).status | Should -Be 'notFound'
    }

    It 'exits 3 without --root' {
        (Invoke-DlCliCaptured -Arguments @('episode-folder', 'Some.Show.S01E02')).ExitCode | Should -Be 3
    }

    It 'exits 3 without a release name' {
        (Invoke-DlCliCaptured -Arguments @('episode-folder', '--root', $TestDrive)).ExitCode | Should -Be 3
    }
}
