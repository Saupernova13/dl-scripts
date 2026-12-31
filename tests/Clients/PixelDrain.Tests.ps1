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
    AfterEach { Reset-DlFakeHttp }

    It 'reads the name and size from the info API and builds the download uri' {
        $http = Use-DlFakeHttp
        $http.AddRoute('^GET https://pixeldrain\.com/api/file/GHyEmhQX/info\n', (New-DlFakeResponse -Text (Get-DlFixture -Area pixeldrain -Name 'info.json' -Raw)))
        $file = InModuleScope DlScripts { Get-PixelDrainFile -Id 'GHyEmhQX' }
        $file.Uri | Should -Be 'https://pixeldrain.com/api/file/GHyEmhQX?download'
        $file.Name | Should -Be 'Saga of the Swamp Thing v01 (2009) (digital) (Marika-Empire).cbz'
        $file.Size | Should -Be 619201729
    }
}
