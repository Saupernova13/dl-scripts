BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
    $script:Drama = (Get-DlFixture -Area kisskh -Name 'drama-4540.json' -Raw) | ConvertFrom-Json
}

Describe 'ConvertFrom-TvEpisodeRange' {
    It 'parses 3, 1-4 and 5-' {
        $one = Invoke-Module 'ConvertFrom-TvEpisodeRange' @{ Range = '3' }
        $one.From | Should -Be 3
        $one.To | Should -Be 3
        $span = Invoke-Module 'ConvertFrom-TvEpisodeRange' @{ Range = '1-4' }
        $span.From | Should -Be 1
        $span.To | Should -Be 4
        $open = Invoke-Module 'ConvertFrom-TvEpisodeRange' @{ Range = '5-' }
        $open.From | Should -Be 5
        $open.To | Should -Be ([int]::MaxValue)
        Invoke-Module 'ConvertFrom-TvEpisodeRange' @{ Range = '' } | Should -BeNullOrEmpty
    }

    It 'rejects junk and backwards ranges as usage errors' {
        foreach ($range in 'abc', '4-1', '-3') {
            $caught = $null
            try { Invoke-Module 'ConvertFrom-TvEpisodeRange' @{ Range = $range } } catch { $caught = $_.Exception }
            $caught | Should -Not -BeNullOrEmpty
            InModuleScope DlScripts -Parameters @{ Caught = $caught } { Test-DlUsageError -Exception $Caught } | Should -BeTrue
        }
    }
}

Describe 'Select-TvEpisode' {
    It 'returns all 12 integer episodes of the fixture, ascending' {
        $selection = Invoke-Module 'Select-TvEpisode' @{ Drama = $script:Drama }
        @($selection.Episodes).Count | Should -Be 12
        $selection.Episodes[0].Number | Should -Be 1
        $selection.Episodes[11].Number | Should -Be 12
        $selection.Skipped | Should -Be 0
    }

    It 'filters by range' {
        @((Invoke-Module 'Select-TvEpisode' @{ Drama = $script:Drama; Range = '3' }).Episodes).Count | Should -Be 1
        @((Invoke-Module 'Select-TvEpisode' @{ Drama = $script:Drama; Range = '1-4' }).Episodes).Count | Should -Be 4
        $fromFive = Invoke-Module 'Select-TvEpisode' @{ Drama = $script:Drama; Range = '5-' }
        @($fromFive.Episodes).Count | Should -Be 8
        $fromFive.Episodes[0].Number | Should -Be 5
    }

    It 'skips and counts fractional recap episodes' {
        $drama = [pscustomobject]@{ episodes = @(
                [pscustomobject]@{ id = 3; number = 2.0 },
                [pscustomobject]@{ id = 2; number = 1.1 },
                [pscustomobject]@{ id = 1; number = 1.0 }) }
        $selection = Invoke-Module 'Select-TvEpisode' @{ Drama = $drama }
        @($selection.Episodes).Count | Should -Be 2
        $selection.Skipped | Should -Be 1
        $selection.Episodes[0].Id | Should -Be 1
    }
}

Describe 'Get-TvEpisodeScan' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Folder = Join-Path $script:Root 'Show'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('/api/DramaList/Episode/13\.png', (New-DlFakeResponse -Json @{ Video = '' }))
        foreach ($id in 1, 2, 3) { $script:Http.AddRoute("/api/DramaList/Episode/$id\.png", (New-DlFakeResponse -Json @{ Video = "https://cdn.test/$id.mp4" })) }
        $script:Http.AddRoute('^HEAD https://cdn\.test/1\.mp4', (New-DlFakeResponse -Bytes (New-DlTestBytes -Length 100)))
        $script:Http.AddRoute('^HEAD https://cdn\.test/2\.mp4', (New-DlFakeResponse -Bytes (New-DlTestBytes -Length 200)))
        $script:Http.AddRoute('https://cdn\.test/3\.mp4', (New-DlFakeResponse -Status 404))
        # Stream sizes are asked on a session of their own.
        Mock -ModuleName DlScripts New-DlHttpClientHandler { $script:Http }
        $script:Episodes = @(1, 2, 3, 13) | ForEach-Object { [pscustomobject]@{ Id = [long]$_; Number = $_ } }
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'makes pending items with their sizes, 0 when a size is unknown, and lists the unreleased' {
        $scan = Invoke-Module 'Get-TvEpisodeScan' @{ Episode = $script:Episodes; Title = 'Show'; Folder = $script:Folder }
        @($scan.Items | ForEach-Object { $_.label }) | Should -Be @('E01', 'E02', 'E03')
        @($scan.Items | ForEach-Object { $_.sizeBytes }) | Should -Be @(100, 200, 0)
        $scan.Items[0].status | Should -Be 'pending'
        $scan.NotReleased | Should -Be @('E13')
        $scan.OnDisk | Should -Be 0
    }

    It 'leaves out episodes already on disk without looking them up' {
        New-Item -ItemType Directory -Path $script:Folder | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $script:Folder 'Show S01E01.mp4'), [byte[]](1))
        [System.IO.File]::WriteAllBytes((Join-Path $script:Folder 'Show S01E02.ts'), [byte[]](1))
        $scan = Invoke-Module 'Get-TvEpisodeScan' @{ Episode = $script:Episodes; Title = 'Show'; Folder = $script:Folder }
        $scan.OnDisk | Should -Be 2
        @($scan.Items | ForEach-Object { $_.label }) | Should -Be @('E03')
        @($script:Http.GetRequests() | Where-Object { [string]$_.Uri -like '*/api/DramaList/Episode/*' }).Count | Should -Be 2
    }

    It 'keeps an episode whose lookup failed, with an unknown size' {
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('/api/DramaList/Episode/', (New-DlFakeResponse -Status 404))
        $scan = Invoke-Module 'Get-TvEpisodeScan' @{ Episode = @($script:Episodes[0]); Title = 'Show'; Folder = $script:Folder }
        @($scan.Items).Count | Should -Be 1
        $scan.Items[0].sizeBytes | Should -Be 0
    }
}
