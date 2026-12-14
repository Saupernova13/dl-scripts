BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Module {
        param([string]$Function, [hashtable]$Arguments = @{})
        InModuleScope DlScripts -Parameters @{ Function = $Function; Arguments = $Arguments } { & $Function @Arguments }
    }
    function script:New-Chapter {
        param([string]$Number, [string]$Label)
        [pscustomobject]@{ Id = "id$Number"; Label = $Label; NumberText = $Number; IsSpecial = (-not $Number) }
    }
}

Describe 'Format-MangaChapterNumber' {
    It 'zero-pads the integer part to three digits and keeps decimals' {
        Invoke-Module 'Format-MangaChapterNumber' @{ Text = '1' } | Should -Be '001'
        Invoke-Module 'Format-MangaChapterNumber' @{ Text = '10.5' } | Should -Be '010.5'
        Invoke-Module 'Format-MangaChapterNumber' @{ Text = '319' } | Should -Be '319'
        Invoke-Module 'Format-MangaChapterNumber' @{ Text = '1200' } | Should -Be '1200'
    }
}

Describe 'Get-MangaChapterPath' {
    BeforeEach { $script:Folder = Join-Path ([System.IO.Path]::GetTempPath()) 'Omniscient Reader' }

    It 'names numbered chapters <Series> Ch.<NNN>.cbz' {
        Invoke-Module 'Get-MangaChapterPath' @{ Folder = $script:Folder; Series = 'Omniscient Reader'; Chapter = (New-Chapter '1' 'Chapter 1') } |
            Should -Be (Join-Path $script:Folder 'Omniscient Reader Ch.001.cbz')
        Invoke-Module 'Get-MangaChapterPath' @{ Folder = $script:Folder; Series = 'Omniscient Reader'; Chapter = (New-Chapter '100.5' 'Chapter 100.5') } |
            Should -Be (Join-Path $script:Folder 'Omniscient Reader Ch.100.5.cbz')
    }

    It 'files specials under Specials with the label cleaned of forbidden characters' {
        Invoke-Module 'Get-MangaChapterPath' @{ Folder = $script:Folder; Series = 'Omniscient Reader'; Chapter = (New-Chapter '' 'Side: Story?') } |
            Should -Be (Join-Path (Join-Path $script:Folder 'Specials') 'Omniscient Reader - Side Story.cbz')
    }

    It 'falls back to the chapter id when the label has nothing usable' {
        Invoke-Module 'Get-MangaChapterPath' @{ Folder = $script:Folder; Series = 'S'; Chapter = (New-Chapter '' '???') } |
            Should -Be (Join-Path (Join-Path $script:Folder 'Specials') 'S - id.cbz')
    }
}

Describe 'Get-MangaSeriesFolder' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is <Root>/<Shelf>/<Series> and creates nothing' {
        $path = Invoke-Module 'Get-MangaSeriesFolder' @{ Root = $script:Root; Shelf = 'Manhwa'; Title = 'Solo Leveling: Ragnarok'; Query = 'solo' }
        $path | Should -Be (Join-Path (Join-Path $script:Root 'Manhwa') 'Solo Leveling - Ragnarok')
        Test-Path -LiteralPath (Join-Path $script:Root 'Manhwa') | Should -BeFalse
    }

    It 'reuses a shelf and a series folder spelled differently' {
        New-Item -ItemType Directory -Path (Join-Path (Join-Path $script:Root 'MANHWA') 'omniscient reader') -Force | Out-Null
        $path = Invoke-Module 'Get-MangaSeriesFolder' @{ Root = $script:Root; Shelf = 'Manhwa'; Title = 'Omniscient Reader'; Query = 'omniscient' }
        $path | Should -Be (Join-Path (Join-Path $script:Root 'MANHWA') 'omniscient reader')
    }

    It 'uses the query when there is no title or it is unusable' {
        (Invoke-Module 'Get-MangaSeriesFolder' @{ Root = $script:Root; Shelf = 'Manga'; Title = ''; Query = 'Berserk' }) | Should -Be (Join-Path (Join-Path $script:Root 'Manga') 'Berserk')
        (Invoke-Module 'Get-MangaSeriesFolder' @{ Root = $script:Root; Shelf = 'Manga'; Title = '???'; Query = 'Berserk' }) | Should -Be (Join-Path (Join-Path $script:Root 'Manga') 'Berserk')
    }
}
