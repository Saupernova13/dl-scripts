# Live tests: real HTTP to libgen.la. Run with Invoke-Tests.ps1 -Live. No full download here.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest -RealNetwork
}

Describe 'Library Genesis (live)' -Tag 'Live' {
    It 'searches and finds a download link for the pick' {
        $found = InModuleScope DlScripts {
            $search = Search-LibGen -Mirrors @('https://libgen.la') -Query 'gods and generals shaara'
            $pick = @(Select-LibGenBook -Books $search.Books -Query 'gods and generals shaara' -Language 'English' `
                    -NovelFormats @('epub', 'azw3', 'mobi', 'pdf') -TextbookFormats @('pdf', 'epub', 'djvu'))[0]
            $ads = Invoke-DlHttp -Uri "https://libgen.la/ads.php?md5=$($pick.Md5)"
            @{ Count = @($search.Books).Count; Pick = $pick; Link = (ConvertFrom-LibGenAdsHtml -Html $ads -Mirror 'https://libgen.la') }
        }
        $found.Count | Should -BeGreaterThan 0
        $found.Pick | Should -Not -BeNullOrEmpty
        $found.Link | Should -Match '^https://libgen\.la/get\.php\?md5=[0-9a-f]{32}&key='
    }
}
