# Live tests: real HTTP to libgen.la. Run with Invoke-Tests.ps1 -Live. No full download here.

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:Lib  = Join-Path (Split-Path -Parent $script:Root) 'lib'
    . (Join-Path $script:Lib 'Platform.ps1')
    . (Join-Path $script:Lib 'MediaFolders.ps1')
    . (Join-Path $script:Root 'LibGen.ps1')
    function Write-Log { param([string]$Message, [string]$Level = 'INFO') }
}

Describe 'Library Genesis (live)' -Tag 'Live' {
    It 'searches and finds a download link for the pick' {
        $s = Invoke-LibGenSearch -Mirrors @('https://libgen.la') -Query 'gods and generals shaara'
        $s.Books.Count | Should -BeGreaterThan 0
        $pick = @(Select-LibGenBook -Books $s.Books -Query 'gods and generals shaara' -Language 'English' `
            -NovelFormats @('epub', 'azw3', 'mobi', 'pdf') -TextbookFormats @('pdf', 'epub', 'djvu'))[0]
        $pick | Should -Not -BeNullOrEmpty
        $ads = Get-LibGenPage "https://libgen.la/ads.php?md5=$($pick.Md5)"
        Get-LibGenDownloadUrl -Html $ads -Mirror 'https://libgen.la' | Should -Match '^https://libgen\.la/get\.php\?md5=[0-9a-f]{32}&key='
    }
}
