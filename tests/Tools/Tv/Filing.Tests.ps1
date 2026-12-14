BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
}

Describe 'Get-TvShowName and Get-TvSeasonNumber' {
    It 'parses <name>' -ForEach @(
        @{ name = 'Avatar Seven Havens S01E13 1080p WEB h264-GRACE'; show = 'Avatar Seven Havens'; season = 1 }
        @{ name = 'Avatar.Seven.Havens.S01E13.1080p.WEB.h264-GRACE[EZTVx.to].mkv'; show = 'Avatar Seven Havens'; season = 1 }
        @{ name = 'Breaking Bad S01-S05 720p Bluray x265-BMF'; show = 'Breaking Bad'; season = $null }
        @{ name = 'The.Office.US.S03.1080p.BluRay.x265'; show = 'The Office US'; season = 3 }
        @{ name = 'Severance.2022.S02E01.1080p'; show = 'Severance (2022)'; season = 2 }
        @{ name = 'Show Name Season 2 Complete 720p'; show = 'Show Name'; season = 2 }
        @{ name = 'Some Show Seasons 1-3 1080p'; show = 'Some Show'; season = $null }
        @{ name = 'Some Show Complete Series 720p'; show = 'Some Show'; season = $null }
    ) {
        Invoke-Module 'Get-TvShowName' @{ TorrentName = $name } | Should -Be $show
        Invoke-Module 'Get-TvSeasonNumber' @{ TorrentName = $name } | Should -Be $season
    }

    It 'strips invalid file-name characters' {
        Invoke-Module 'Get-TvShowName' @{ TorrentName = 'Who: Is? This S01E01' } | Should -Be 'Who Is This'
    }

    It 'returns null when nothing sensible remains' {
        Invoke-Module 'Get-TvShowName' @{ TorrentName = 'S01E01 1080p' } | Should -BeNullOrEmpty
    }
}

Describe 'Resolve-TvShowFolder' {
    BeforeEach {
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'Abbott Elementary (2021)') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'Bluey (2018)') -Force | Out-Null
    }

    It 'reuses an existing folder that carries a year' {
        Invoke-Module 'Resolve-TvShowFolder' @{ Root = $TestDrive; Name = 'Abbott Elementary' } | Should -Be (Join-Path $TestDrive 'Abbott Elementary (2021)')
    }

    It 'matches case-insensitively and ignores punctuation' {
        Invoke-Module 'Resolve-TvShowFolder' @{ Root = $TestDrive; Name = 'bluey' } | Should -Be (Join-Path $TestDrive 'Bluey (2018)')
        Invoke-Module 'Resolve-TvShowFolder' @{ Root = $TestDrive; Name = 'Abbott Elementary (2021)' } | Should -Be (Join-Path $TestDrive 'Abbott Elementary (2021)')
    }

    It 'returns a new path under the root without creating it' {
        $path = Invoke-Module 'Resolve-TvShowFolder' @{ Root = $TestDrive; Name = 'New Show' }
        $path | Should -Be (Join-Path $TestDrive 'New Show')
        Test-Path -LiteralPath $path | Should -BeFalse
    }
}

Describe 'Get-TvSavePath' {
    It 'files a single episode under the season folder' {
        Invoke-Module 'Get-TvSavePath' @{ Root = $TestDrive; TorrentName = 'Avatar Seven Havens S01E13 1080p WEB h264-GRACE'; Fallback = 'avatar' } |
            Should -Be (Join-Path (Join-Path $TestDrive 'Avatar Seven Havens') 'Season 01')
    }

    It 'omits the season folder for a complete series, flagged or by its name' {
        $folder = Join-Path $TestDrive 'Breaking Bad'
        Invoke-Module 'Get-TvSavePath' @{ Root = $TestDrive; TorrentName = 'Breaking Bad S01-S05 720p Bluray x265-BMF'; Fallback = 'Breaking Bad'; CompleteSeries = $true } | Should -Be $folder
        Invoke-Module 'Get-TvSavePath' @{ Root = $TestDrive; TorrentName = 'Breaking Bad S01-S05 720p Bluray x265-BMF'; Fallback = 'Breaking Bad' } | Should -Be $folder
        Invoke-Module 'Get-TvSavePath' @{ Root = $TestDrive; TorrentName = 'Breaking Bad S02 720p'; Fallback = 'Breaking Bad'; CompleteSeries = $true } | Should -Be $folder
    }

    It 'falls back to the query when the name has no show, and to the root when nothing is usable' {
        Invoke-Module 'Get-TvSavePath' @{ Root = $TestDrive; TorrentName = '1080p'; Fallback = 'My: Query' } | Should -Be (Join-Path $TestDrive 'My Query')
        Invoke-Module 'Get-TvSavePath' @{ Root = $TestDrive; TorrentName = '1080p'; Fallback = '?' } | Should -Be $TestDrive
    }
}

Describe 'KissKH files' {
    It 'builds the episode stem' {
        Invoke-Module 'Get-TvEpisodeStem' @{ Title = 'Bad Buddy'; Number = 7 } | Should -Be 'Bad Buddy S01E07'
        Invoke-Module 'Get-TvEpisodeStem' @{ Title = 'Bad Buddy'; Number = 12 } | Should -Be 'Bad Buddy S01E12'
    }

    It 'strips filesystem-hostile characters from the folder and the stem' {
        Invoke-Module 'Get-TvDramaFolder' @{ Root = $TestDrive; Title = 'Who: Am I? <1> "x" a/b\c|d*.' } | Should -Be (Join-Path $TestDrive 'Who - Am I 1 x abcd')
        Invoke-Module 'Get-TvEpisodeStem' @{ Title = '  Title...  '; Number = 1 } | Should -Be 'Title S01E01'
    }

    It 'finds a finished episode as .mp4 or .ts, and not a .part' {
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'Show') | Out-Null
        $folder = Join-Path $TestDrive 'Show'
        [System.IO.File]::WriteAllBytes((Join-Path $folder 'Show S01E01.mp4'), [byte[]](1))
        [System.IO.File]::WriteAllBytes((Join-Path $folder 'Show S01E02.ts'), [byte[]](1))
        [System.IO.File]::WriteAllBytes((Join-Path $folder 'Show S01E03.mp4.part'), [byte[]](1))
        Invoke-Module 'Find-TvEpisodeFile' @{ Folder = $folder; Stem = 'Show S01E01' } | Should -Be (Join-Path $folder 'Show S01E01.mp4')
        Invoke-Module 'Find-TvEpisodeFile' @{ Folder = $folder; Stem = 'Show S01E02' } | Should -Be (Join-Path $folder 'Show S01E02.ts')
        Invoke-Module 'Find-TvEpisodeFile' @{ Folder = $folder; Stem = 'Show S01E03' } | Should -BeNullOrEmpty
    }
}
