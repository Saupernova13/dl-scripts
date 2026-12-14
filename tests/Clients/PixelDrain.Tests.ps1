BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Get-PixelDrainId' {
    It 'finds the id in a /u/ link and nothing in other links' -TestCases @(
        @{ Uri = 'https://pixeldrain.com/u/GHyEmhQX'; Id = 'GHyEmhQX' }
        @{ Uri = 'http://www.pixeldrain.com/u/Ab12?x=1'; Id = 'Ab12' }
        @{ Uri = 'https://fs3.comicfiles.ru/file.zip'; Id = $null }
        @{ Uri = 'https://pixeldrain.com/l/abc'; Id = $null }
    ) {
        InModuleScope DlScripts -Parameters @{ Uri = $Uri } { Get-PixelDrainId -Uri $Uri } | Should -Be $Id
    }
}

Describe 'Get-PixelDrainFile' {
    It 'reads the name and size from the info API and builds the download uri' {
        $asked = @{}
        Mock -ModuleName DlScripts Invoke-DlHttp {
            $asked.Uri = $Uri
            $asked.As = $As
            (Get-DlFixture -Area pixeldrain -Name 'info.json' -Raw) | ConvertFrom-Json
        }
        $file = InModuleScope DlScripts { Get-PixelDrainFile -Id 'GHyEmhQX' }
        $asked.Uri | Should -Be 'https://pixeldrain.com/api/file/GHyEmhQX/info'
        $asked.As | Should -Be 'Json'
        $file.Uri | Should -Be 'https://pixeldrain.com/api/file/GHyEmhQX?download'
        $file.Name | Should -Be 'Saga of the Swamp Thing v01 (2009) (digital) (Marika-Empire).cbz'
        $file.Size | Should -Be 619201729
    }
}
