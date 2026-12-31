# Tests for Tools/Rom/WiiArchive.ps1 and the wiiarchive source: the index built from archive.org file lists, matching
# Redump names, the download URL, the source order and the job. archive.org is a fake and no worker starts.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Wii archive index' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Wait-DlDelay { }
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot $script:Root
    }

    It 'keeps the zips of every item, item-prefixed and numbered in order' {
        InModuleScope DlScripts {
            $doc = ConvertTo-WiiIndex -ItemFiles @{
                'Part2' = @(@{ name = 'B (USA).zip'; size = 2 })
                'Part1' = @(@{ name = 'A (USA).zip'; size = 1 }, @{ name = 'Part1_files.xml'; size = 9 })
            }
            @($doc.files | ForEach-Object { $_.path }) | Should -Be @('Part1/A (USA).zip', 'Part2/B (USA).zip')
            @($doc.files | ForEach-Object { $_.index }) | Should -Be @(0, 1)
        }
    }

    It 'reads archive.org once, keeps a stale cache when it is offline, and fails with no cache at all' {
        $http = Use-DlFakeHttp
        $http.AddRoute('/metadata/Wii-Redump-2024-Individual-Games-Part\d/files', (New-DlFakeResponse -Json @{ result = @(@{ name = 'Game.zip'; size = '1'; source = 'original' }) }))
        InModuleScope DlScripts {
            @((Import-WiiIndex).files).Count | Should -Be 6
            @((Import-WiiIndex).files).Count | Should -Be 6
        }
        @($http.GetRequests()).Count | Should -Be 6

        $offline = Use-DlFakeHttp
        $offline.AddRoute('.', (New-DlFakeResponse -Fault))
        InModuleScope DlScripts {
            (Get-Item -LiteralPath (Get-WiiIndexPath)).LastWriteTime = (Get-Date).AddDays(-40)
            @((Import-WiiIndex).files).Count | Should -Be 6
            Remove-Item -LiteralPath (Get-WiiIndexPath)
            { Import-WiiIndex } | Should -Throw
        }
        @($offline.GetRequests()).Count | Should -BeGreaterThan 0
    }

    It 'escapes each part of the download URL' {
        # Windows PowerShell leaves brackets as they are and pwsh escapes them; archive.org takes both.
        $url = InModuleScope DlScripts { Get-WiiArchiveUrl -Path 'Wii-Redump-2024-Individual-Games-Part4/Zack & Wiki (USA) (En,Fr).zip' }
        $url | Should -Not -Match '[ &,]'
        [uri]::UnescapeDataString($url) | Should -Be 'https://archive.org/download/Wii-Redump-2024-Individual-Games-Part4/Zack & Wiki (USA) (En,Fr).zip'
    }
}

Describe 'Wii archive matching' {
    BeforeAll {
        $part = 'Wii-Redump-2024-Individual-Games-Part4'
        $script:Index = [pscustomobject]@{
            files = @(
                [pscustomobject]@{ index = 0; path = "$part/Ookami (Japan).zip"; length = 1 }
                [pscustomobject]@{ index = 1; path = "$part/Ookami (USA) (Beta).zip"; length = 1 }
                [pscustomobject]@{ index = 2; path = "$part/Ookami (USA).zip"; length = 1 }
                [pscustomobject]@{ index = 3; path = "$part/Pokemon Battle Revolution (USA).zip"; length = 1 }
                [pscustomobject]@{ index = 4; path = "$part/Super Mario Galaxy 2 (USA) (En,Fr,Es).zip"; length = 1 }
                [pscustomobject]@{ index = 5; path = "$part/Super Mario Galaxy (USA) (En,Fr,Es).zip"; length = 1 }
                [pscustomobject]@{ index = 6; path = 'Archive/Sony - PlayStation 2/Okami (USA).zip'; length = 1 }
            )
        }
    }

    It 'takes <Want> for "<Query>" (region <Region>)' -TestCases @(
        @{ Query = 'Okami'; Region = ''; Want = 'Ookami (USA).zip' }
        @{ Query = 'Okami'; Region = 'japan'; Want = 'Ookami (Japan).zip' }
        @{ Query = "Pok$([char]0xE9)mon Battle Revolution"; Region = ''; Want = 'Pokemon Battle Revolution (USA).zip' }
        @{ Query = 'Super Mario Galaxy'; Region = ''; Want = 'Super Mario Galaxy (USA) (En,Fr,Es).zip' }
    ) {
        $path = InModuleScope DlScripts -Parameters @{ Index = $script:Index; Query = $Query; Region = $Region } {
            (Find-RedumpMatch -Index $Index -Query $Query -Region $Region -PathRx $script:WII_ARCHIVE_PATH_RX).Chosen.Path
        }
        Split-Path -Leaf $path | Should -Be $Want
    }

    It 'never offers the beta or a file outside the Wii items' {
        $paths = InModuleScope DlScripts -Parameters @{ Index = $script:Index } {
            @((Find-RedumpMatch -Index $Index -Query 'Okami' -PathRx $script:WII_ARCHIVE_PATH_RX).Candidates | ForEach-Object { $_.Path })
        }
        $paths.Count | Should -Be 2
        $paths | Should -Not -Match 'Beta|PlayStation'
    }
}

Describe 'Wii archive source' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-DlTestConfig @{ destinations = @{ rom = (Join-Path $script:Root 'roms') } }
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
    }
    AfterEach { Remove-DlTestRoot $script:Root }

    It 'comes after The Repo and before the bot, for Wii only' {
        InModuleScope DlScripts {
            $plan = [pscustomobject]@{ Primary = 'rgt'; Fallback = $true }
            @(Get-RomSourcesFor -Request ([pscustomobject]@{ Source = 'auto'; Slug = 'wii-iso'; To = ''; Plan = $plan })).Name | Should -Be @('rgt', 'wiiarchive', 'telegram')
            @(Get-RomSourcesFor -Request ([pscustomobject]@{ Source = 'rgt'; Slug = 'wii-iso'; To = ''; Plan = $plan })).Name | Should -Not -Contain 'wiiarchive'
            @(Get-RomSourcesFor -Request ([pscustomobject]@{ Source = 'auto'; Slug = 'gamecube'; To = ''; Plan = $plan })).Name | Should -Not -Contain 'wiiarchive'
        }
    }

    It 'starts one web job into the wii folder and returns it again for the same pick' {
        InModuleScope DlScripts -Parameters @{ Root = (Join-Path $script:Root 'roms') } {
            $candidate = [pscustomobject]@{ Path = 'Wii-Redump-2024-Individual-Games-Part4/Ookami (USA).zip'; Title = 'Ookami'; Length = 5 }
            $option = [pscustomobject]@{ index = 0; source = 'wiiarchive'; title = 'Ookami'; detail = 'd'; picked = $true; Raw = $candidate }
            $request = [pscustomobject]@{ Root = $Root; Query = 'Okami'; Region = ''; Platform = 'wii'; NoExtract = $false; NoSteam = $true; To = '' }
            $job = Start-RomOption -Option $option -Request $request
            $job.destination | Should -Be (Join-Path $Root 'wii')
            $job.state.kind | Should -Be 'web'
            [uri]::UnescapeDataString(@($job.state.items)[0].url) | Should -Be 'https://archive.org/download/Wii-Redump-2024-Individual-Games-Part4/Ookami (USA).zip'
            (Start-RomOption -Option $option -Request $request).id | Should -Be $job.id
            @(Get-DlJobList).Count | Should -Be 1
        }
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
    }
}
