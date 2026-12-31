# Tests for Tools/Rom/RedumpMatch.ps1 - matching a title against a Redump archive index.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Redump matcher' {
    It 'reports no match, instead of failing, when no title fits' {
        InModuleScope DlScripts {
            $index = [pscustomobject]@{ files = @([pscustomobject]@{ index = 0; path = 'Archive/Sony - PlayStation 2/Okami (USA).zip'; length = 1 }) }
            $match = Find-RedumpMatch -Index $index -Query 'Zelda' -PathRx $script:PS2_ARCHIVE_PATH_RX
            $match.File | Should -BeNullOrEmpty
            $match.Reason | Should -Match 'no title'
        }
    }
}
