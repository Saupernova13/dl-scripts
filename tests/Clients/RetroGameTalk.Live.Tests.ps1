# Live tests: real HTTP to retrogametalk.com. Run with Invoke-Tests.ps1 -Live. No download here.
#
# The mocked suite cannot notice that the site renamed a category, changed a filter value or
# started demanding a login; these assert against the live catalogue.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest -RealNetwork
}

Describe 'RetroGameTalk (live)' -Tag 'Live' {
    It 'still gates only in the browser, never server-side' {
        $html = InModuleScope DlScripts { Invoke-RgtWeb -Uri 'https://retrogametalk.com/repo/' }
        $html | Should -Match 'game-container|games-loop'
        $html | Should -Not -Match '<form[^>]*action="/login/login"'
    }

    It 'lists games on a category page and filters a search by platform' {
        $found = InModuleScope DlScripts {
            $listing = @(Get-RgtResultsFromHtml -Html (Invoke-RgtWeb -Uri 'https://retrogametalk.com/repo/ps2-iso/'))
            $word = ($listing[0].Title -split '\s+')[0]
            @{ Listing = $listing; Search = @(Search-RetroGameTalk -Query $word -PlatformSlug 'ps2-iso') }
        }
        $found.Listing.Count | Should -BeGreaterThan 0
        $found.Search.Count | Should -BeGreaterThan 0
    }

    It 'reveals download links for a game' {
        $links = InModuleScope DlScripts {
            $first = @(Get-RgtResultsFromHtml -Html (Invoke-RgtWeb -Uri 'https://retrogametalk.com/repo/ps2-iso/'))[0]
            @(Get-RgtDownloadLinks -GamePageUrl $first.Url)
        }
        $links.Count | Should -BeGreaterThan 0
    }
}
