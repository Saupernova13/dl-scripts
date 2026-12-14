BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:New-Game {
        param([string]$Title, [string]$Slug, [string]$Type)
        [pscustomobject]@{ Title = $Title; Slug = $Slug; Url = "https://appnetica.com/games/$Slug"; PublicationType = $Type }
    }
}

Describe 'Test-GameSteamVersion' {
    It 'says <Expected> for type <Type> and slug <Slug>' -ForEach @(
        @{ Type = 'steam_folder'; Slug = 'x-steam'; Expected = $true }
        @{ Type = 'steam_rip'; Slug = 'x'; Expected = $true }
        @{ Type = ''; Slug = 'game-steam'; Expected = $true }
        @{ Type = 'dec'; Slug = 'x-steam-dec'; Expected = $false }
        @{ Type = 'fitgirl'; Slug = 'x-steam'; Expected = $false }
        @{ Type = 'dodi'; Slug = 'x'; Expected = $false }
        @{ Type = 'repack_other'; Slug = 'x-steam'; Expected = $false }
        @{ Type = 'gog'; Slug = 'x'; Expected = $false }
    ) {
        InModuleScope DlScripts -Parameters @{ Type = $Type; Slug = $Slug } { Test-GameSteamVersion -PublicationType $Type -Slug $Slug } | Should -Be $Expected
    }
}

Describe 'Get-GameCandidate' {
    It 'keeps the Steam folder versions in the site order and cuts to -Max' {
        $games = @(
            (New-Game 'A' 'a-steam-dec' 'dec'), (New-Game 'A' 'a-steam' 'steam_folder'),
            (New-Game 'B' 'b' 'gog'), (New-Game 'C' 'c-steam' 'steam_rip'), (New-Game 'D' 'd-steam' 'steam_folder')
        )
        $kept = @(InModuleScope DlScripts -Parameters @{ Games = $games } { Get-GameCandidate -Game $Games -Max 2 })
        $kept.Slug | Should -Be @('a-steam', 'c-steam')
    }

    It 'gives nothing for nothing' {
        @(InModuleScope DlScripts { Get-GameCandidate -Game @() -Max 5 }).Count | Should -Be 0
    }

    It 'works on the captured elden ring search' {
        $games = @(InModuleScope DlScripts -Parameters @{ Json = (Get-DlFixture -Area appnetica -Name 'search-elden-ring.json' -Raw) } { ConvertFrom-AppneticaSearchJson -Json $Json })
        $kept = @(InModuleScope DlScripts -Parameters @{ Games = $games } { Get-GameCandidate -Game $Games -Max 10 })
        $kept.Count | Should -Be 1
        $kept[0].Slug | Should -Be 'elden-ring-steam'
    }
}
