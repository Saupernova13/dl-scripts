BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
    function script:New-Result { param([string]$Id, [string]$Title) [pscustomobject]@{ Id = $Id; Title = $Title } }
    $script:Chapters = @(Invoke-Module 'ConvertFrom-WeebCentralChapterHtml' @{ Html = (Get-DlFixture -Area weebcentral -Name 'chapters.html' -Raw) })
    $script:Series = Invoke-Module 'ConvertFrom-WeebCentralSeriesHtml' @{ Html = (Get-DlFixture -Area weebcentral -Name 'series.html' -Raw); Id = '01J76XYDMWWJX3T4BFWR84FQQK' }
    $script:Rows = @(Invoke-Module 'ConvertFrom-NyaaSearchHtml' @{ Html = (Get-DlFixture -Area nyaa -Name 'search-overlord.html' -Raw) })
}

Describe 'Select-MangaSeries' {
    It 'prefers the exact normalized title over an earlier partial hit' {
        $results = @((New-Result 'A' "Omniscient Reader's Viewpoint Side Story"), (New-Result 'B' 'Omniscient Reader'))
        (Invoke-Module 'Select-MangaSeries' @{ Results = $results; Query = 'omniscient-reader!' }).Id | Should -Be 'B'
    }

    It 'falls back to the first hit holding every query word, else nothing' {
        $results = @((New-Result 'A' 'Reader Of Nothing'), (New-Result 'B' "Omniscient Reader's Viewpoint"))
        (Invoke-Module 'Select-MangaSeries' @{ Results = $results; Query = 'Omniscient Reader' }).Id | Should -Be 'B'
        Invoke-Module 'Select-MangaSeries' @{ Results = $results; Query = 'Berserk' } | Should -BeNullOrEmpty
        Invoke-Module 'Select-MangaSeries' @{ Results = @(); Query = 'Berserk' } | Should -BeNullOrEmpty
        Invoke-Module 'Select-MangaSeries' @{ Results = $results; Query = '!!!' } | Should -BeNullOrEmpty
    }
}

Describe 'Get-MangaShelf' {
    It 'picks the shelf: override, then type, then Manga' {
        Invoke-Module 'Get-MangaShelf' @{ Series = $script:Series } | Should -Be 'Manhwa'
        Invoke-Module 'Get-MangaShelf' @{ Series = [pscustomobject]@{ Type = 'Manga' } } | Should -Be 'Manga'
        Invoke-Module 'Get-MangaShelf' @{ Series = [pscustomobject]@{ Type = 'Manhua' } } | Should -Be 'Webtoons'
        Invoke-Module 'Get-MangaShelf' @{ Series = [pscustomobject]@{ Type = 'OEL' } } | Should -Be 'Webtoons'
        Invoke-Module 'Get-MangaShelf' @{ Series = $null } | Should -Be 'Manga'
        Invoke-Module 'Get-MangaShelf' @{ Override = 'manga'; Series = $script:Series } | Should -Be 'Manga'
        Invoke-Module 'Get-MangaShelf' @{ Override = 'WEBTOONS'; Series = [pscustomobject]@{ Type = 'Manga' } } | Should -Be 'Webtoons'
        Invoke-Module 'Get-MangaShelf' @{ Override = 'manhwa'; Series = [pscustomobject]@{ Type = 'Manga' } } | Should -Be 'Manhwa'
    }
}

Describe 'Get-MangaMode' {
    It 'decides the mode' -ForEach @(
        @{ fc = $true; fv = $false; shelf = 'Manga'; wc = $true; ny = $true; want = 'chapters' }
        @{ fc = $true; fv = $false; shelf = 'Manga'; wc = $false; ny = $true; want = 'need-weebcentral' }
        @{ fc = $false; fv = $true; shelf = 'Webtoons'; wc = $true; ny = $true; want = 'torrent' }
        @{ fc = $false; fv = $true; shelf = 'Manga'; wc = $true; ny = $false; want = 'need-nyaa' }
        @{ fc = $false; fv = $false; shelf = 'Webtoons'; wc = $true; ny = $true; want = 'chapters' }
        @{ fc = $false; fv = $false; shelf = 'Manhwa'; wc = $true; ny = $true; want = 'chapters' }
        @{ fc = $false; fv = $false; shelf = 'Webtoons'; wc = $false; ny = $true; want = 'torrent' }
        @{ fc = $false; fv = $false; shelf = 'Manga'; wc = $true; ny = $true; want = 'torrent' }
        @{ fc = $false; fv = $false; shelf = 'Manga'; wc = $true; ny = $false; want = 'chapters' }
        @{ fc = $false; fv = $false; shelf = 'Manga'; wc = $false; ny = $false; want = 'none' }
    ) {
        Invoke-Module 'Get-MangaMode' @{ ForceChapters = $fc; ForceVolumes = $fv; Shelf = $shelf; HasWeebCentral = $wc; HasNyaa = $ny } | Should -Be $want
    }
}

Describe 'Select-MangaChapter' {
    It 'applies --from and --to to numbered chapters only' {
        @((Invoke-Module 'Select-MangaChapter' @{ Chapters = $script:Chapters; From = 100; To = 318 }).Label) | Should -Be @('Chapter 100.5', 'Chapter 317', 'Chapter 318')
        @((Invoke-Module 'Select-MangaChapter' @{ Chapters = $script:Chapters; From = 318 }).Label) | Should -Be @('Chapter 318', 'Chapter 319')
        @((Invoke-Module 'Select-MangaChapter' @{ Chapters = $script:Chapters; To = 1 }).Label) | Should -Be @('Chapter 0', 'Chapter 1')
    }

    It 'treats a range that starts at 0 as a range' {
        @((Invoke-Module 'Select-MangaChapter' @{ Chapters = $script:Chapters; From = 0; To = 0 }).Label) | Should -Be @('Chapter 0')
    }

    It 'keeps specials when no range is given' {
        @(Invoke-Module 'Select-MangaChapter' @{ Chapters = $script:Chapters }).Count | Should -Be 7
    }
}

Describe 'nyaa relevance and score' {
    It 'rejects novels and audiobooks, keeps manga' {
        $keep = @($script:Rows | Where-Object { Invoke-Module 'Test-MangaNyaaRelevant' @{ Title = $_.Title; Query = 'overlord' } })
        @($keep.Id | Sort-Object) | Should -Be @('1590403', '1672476', '1694456', '1886021', '2055077')
        Invoke-Module 'Test-MangaNyaaRelevant' @{ Title = 'Overlord - Vol 16 (Audiobook) [Troglodyte]'; Query = 'overlord' } | Should -BeFalse
        Invoke-Module 'Test-MangaNyaaRelevant' @{ Title = 'Overlord LN Vols 01-12 [EPUB]'; Query = 'overlord' } | Should -BeFalse
    }

    It 'needs every query word in the title' {
        Invoke-Module 'Test-MangaNyaaRelevant' @{ Title = 'Overlord v01-16 [Yen Press]'; Query = 'overlord manga' } | Should -BeFalse
        Invoke-Module 'Test-MangaNyaaRelevant' @{ Title = 'Overlord (Manga) Vol.18'; Query = 'overlord manga' } | Should -BeTrue
    }

    It 'scores a digital volume-range pack above a popular single volume' {
        Invoke-Module 'Get-MangaNyaaScore' @{ Title = 'Overlord v01-13 (2019-2025) (Digital) (Ushi)'; Seeders = 3 } | Should -Be 1203
        Invoke-Module 'Get-MangaNyaaScore' @{ Title = 'Overlord (Manga) Vol.18'; Seeders = 400 } | Should -Be 400
        Invoke-Module 'Get-MangaNyaaScore' @{ Title = 'Berserk Complete'; Seeders = 1 } | Should -Be 1001
        Invoke-Module 'Get-MangaNyaaScore' @{ Title = 'Overlord (Manga) Vol.16 - Vol.17'; Seeders = 4 } | Should -Be 1004
    }
}

Describe 'Test-MangaComicFile' {
    It 'accepts a pack of cbz files' {
        $names = @(Invoke-Module 'ConvertFrom-NyaaFileListHtml' @{ Html = (Get-DlFixture -Area nyaa -Name 'view-manga.html' -Raw) } | ForEach-Object { $_.Name })
        $names.Count | Should -Be 19
        Invoke-Module 'Test-MangaComicFile' @{ Name = $names } | Should -BeTrue
    }

    It 'rejects an epub light novel pack' {
        $names = @(Invoke-Module 'ConvertFrom-NyaaFileListHtml' @{ Html = (Get-DlFixture -Area nyaa -Name 'view-novel.html' -Raw) } | ForEach-Object { $_.Name })
        $names.Count | Should -Be 36
        Invoke-Module 'Test-MangaComicFile' @{ Name = $names } | Should -BeFalse
    }

    It 'rejects a pdf or audio pack and an empty list' {
        Invoke-Module 'Test-MangaComicFile' @{ Name = @('a.pdf', 'b.pdf', 'c.jpg') } | Should -BeFalse
        Invoke-Module 'Test-MangaComicFile' @{ Name = @('a.m4b', 'b.mp3') } | Should -BeFalse
        Invoke-Module 'Test-MangaComicFile' @{ Name = @() } | Should -BeFalse
    }

    It 'accepts loose page images' {
        Invoke-Module 'Test-MangaComicFile' @{ Name = @('001.jpg', '002.jpg', '003.png') } | Should -BeTrue
    }
}

Describe 'Get-MangaNyaaCandidate and Select-MangaNyaaPick' {
    BeforeEach {
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        # nyaa.si: the search capture, the light novel pack's file list for 1694456 and the manga one for the rest.
        function script:Set-Nyaa {
            param([int]$ViewStatus = 200)
            $script:Http = Use-DlFakeHttp
            $script:Http.AddRoute('^GET https://nyaa\.si/\?', (New-DlFakeResponse -Text (Get-DlFixture -Area nyaa -Name 'search-overlord.html' -Raw)))
            $script:Http.AddRoute('^GET https://nyaa\.si/view/1694456\n', (New-DlFakeResponse -Status $ViewStatus -Text (Get-DlFixture -Area nyaa -Name 'view-novel.html' -Raw)))
            $script:Http.AddRoute('^GET https://nyaa\.si/view/', (New-DlFakeResponse -Status $ViewStatus -Text (Get-DlFixture -Area nyaa -Name 'view-manga.html' -Raw)))
        }
        function script:Get-Asked { @($script:Http.GetRequests() | ForEach-Object { [string]$_.Uri }) }
        Set-Nyaa
    }
    AfterEach { Reset-DlFakeHttp }

    It 'ranks by score, verifies only the top three and marks the novel pack rejected' {
        $candidates = @(Invoke-Module 'Get-MangaNyaaCandidate' @{ Query = 'overlord' })
        @($candidates.Id) | Should -Be @('2055077', '1694456', '1590403', '1886021', '1672476')
        @($candidates.Verified) | Should -Be @($true, $false, $true, $null, $null)
        @(Get-Asked | Where-Object { $_ -notmatch '/view/' }).Count | Should -Be 1
        @(Get-Asked | Where-Object { $_ -match '/view/' }).Count | Should -Be 3
        (Invoke-Module 'Select-MangaNyaaPick' @{ Candidates = $candidates; MinSeeds = 5 }).Id | Should -Be '2055077'
        Invoke-Module 'Select-MangaNyaaPick' @{ Candidates = $candidates; MinSeeds = 50 } | Should -BeNullOrEmpty
        (Invoke-Module 'Select-MangaNyaaPick' @{ Candidates = $candidates; MinSeeds = 1 }).Id | Should -Be '2055077'
    }

    It 'searches the English-translated literature category sorted by seeders' {
        Invoke-Module 'Get-MangaNyaaCandidate' @{ Query = 'overlord' } | Out-Null
        @(Get-Asked)[0] | Should -Be 'https://nyaa.si/?f=0&c=3_1&q=overlord&s=seeders&o=desc'
    }

    It 'leaves a row unchecked when its file list cannot be read' {
        Set-Nyaa -ViewStatus 404
        $candidates = @(Invoke-Module 'Get-MangaNyaaCandidate' @{ Query = 'overlord' })
        @($candidates.Verified | Where-Object { $null -ne $_ }).Count | Should -Be 0
        Invoke-Module 'Select-MangaNyaaPick' @{ Candidates = $candidates } | Should -BeNullOrEmpty
    }
}
