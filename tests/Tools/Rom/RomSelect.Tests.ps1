# Tests for Tools/Rom/RomSelect.ps1 - which Repo result and which download links the rom tool takes.
#
# Fixtures under tests/fixtures/rom/ are trimmed captures of real Repo pages. Nothing is mocked: selection is
# pure.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Select-*', 'Get-RgtRegions', 'Get-RomFailureReason', 'Get-VitaLink*', 'Get-RgtResultsFromHtml', 'Get-LinksFromHtml', 'Get-Ps2*', 'ConvertTo-RomMatchText', 'Resolve-RomRegion', 'Test-RomPhrase', 'Get-RomRegionRank', 'Test-TgResultsCoverQuery'
    InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }

    function script:Get-Fixture {
        param([string]$Name)
        Get-DlFixture -Area rom -Name $Name -Raw
    }
}

Describe 'Link selection' {

    BeforeAll {
        function New-Link {
            param($Label)
            [PSCustomObject]@{ Label = $Label; Url = "https://dl1.retrogametalk.com/download.php?file=$Label&key=1" }
        }
    }

    It 'drops demos, betas and samplers' {
        $links = @(New-Link 'Game (USA) (Demo).7z'), (New-Link 'Game (USA).7z')
        (Select-DownloadLinks -Links $links)[0].Label | Should -BeExactly 'Game (USA).7z'
    }

    It 'keeps a demo when it is the only thing on offer' {
        $links = @(New-Link 'Game (USA) (Demo).7z')
        $r = @(Select-DownloadLinks -Links $links)
        $r.Count    | Should -Be 1
        $r[0].Label | Should -BeExactly 'Game (USA) (Demo).7z'
    }

    It 'prefers an English or undub release' {
        $links = @(New-Link 'Game (Japan).7z'), (New-Link 'Game (Japan) (English).7z')
        (Select-DownloadLinks -Links $links)[0].Label | Should -Match 'English'
    }

    It 'prefers USA once language ties' {
        $links = @(New-Link 'Game (Europe).7z'), (New-Link 'Game (USA).7z')
        (Select-DownloadLinks -Links $links)[0].Label | Should -Match 'USA'
    }

    It 'returns one link per disc for a multi-disc set, in order' {
        $links = @(New-Link 'Game (USA) (Disc 2).7z'), (New-Link 'Game (USA) (Disc 1).7z'), (New-Link 'Game (USA) (Disc 3).7z')
        $r = @(Select-DownloadLinks -Links $links)
        $r.Count | Should -Be 3
        $r[0].Label | Should -Match 'Disc 1'
        $r[1].Label | Should -Match 'Disc 2'
        $r[2].Label | Should -Match 'Disc 3'
    }

    It 'does not treat a single disc as a multi-disc set' {
        @(Select-DownloadLinks -Links @((New-Link 'Game (USA) (Disc 1).7z'))).Count | Should -Be 1
    }

    It 'picks exactly one link from the real reveal fixture' {
        $r = @(Select-DownloadLinks -Links @(Get-LinksFromHtml (Get-Fixture 'reveal-response.html')))
        $r.Count    | Should -Be 1
        $r[0].Label | Should -BeExactly 'Shin Megami Tensei - Persona 3 FES (USA).7z'
    }

    It 'returns nothing when given nothing' {
        @(Select-DownloadLinks -Links @()).Count | Should -Be 0
    }
}

Describe 'PS Vita build selection' {

    BeforeAll {
        function New-Link {
            param($Label)
            [PSCustomObject]@{ Label = $Label; Url = "https://dl1.retrogametalk.com/download.php?file=$Label&key=1" }
        }

        # Both builds of one game as The Repo lists them: identical but for the marker.
        function New-VitaPair {
            param([string]$Emu, [string]$Console)
            return @((New-Link $Emu), (New-Link $Console))
        }

        $script:Pair = New-VitaPair 'Danganronpa V3 (USA)(PCSE01100)[vita3k].zip' `
                                    'Danganronpa V3 (USA)(PCSE01100)[NoNpDrm].zip'
    }

    It 'takes the Vita3K build by default' {
        $r = @(Select-DownloadLinks -Links $script:Pair -PlatformSlug 'vita' -VitaBuild 'emu')
        $r.Count    | Should -Be 1
        $r[0].Label | Should -Match 'vita3k'
    }

    It 'takes the console build when asked for it' {
        $r = @(Select-DownloadLinks -Links $script:Pair -PlatformSlug 'vita' -VitaBuild 'console')
        $r.Count    | Should -Be 1
        $r[0].Label | Should -Match 'NoNpDrm'
    }

    It 'ignores the order the page happens to list them in' {
        # The live catalogue puts either build first, so position must never decide.
        $reversed = @($script:Pair[1], $script:Pair[0])
        (Select-DownloadLinks -Links $reversed -PlatformSlug 'vita' -VitaBuild 'emu')[0].Label |
            Should -Match 'vita3k'
    }

    It 'falls back to the console build when there is no Vita3K one' {
        # Console-only titles are common. A build you have to convert beats no download.
        $links = @(New-Link 'Sparkle 2 (USA)(NoNPDrm)(PCSE00454).7z')
        $r = @(Select-DownloadLinks -Links $links -PlatformSlug 'vita' -VitaBuild 'emu')
        $r.Count    | Should -Be 1
        $r[0].Label | Should -Match 'NoNPDrm'
        # ...and the caller must see it did NOT get what it asked for, or it would keep a
        # NoNpDrm archive zipped as if Vita3K were going to import it.
        Get-VitaLinksBuild -Links $r | Should -BeExactly 'console'
    }

    It 'falls back to an unmarked release rather than returning nothing' {
        $links = @(New-Link 'Miku Miku Hockey (Japan).zip')
        $r = @(Select-DownloadLinks -Links $links -PlatformSlug 'vita' -VitaBuild 'emu')
        $r.Count | Should -Be 1
        Get-VitaLinksBuild -Links $r | Should -BeExactly ''
    }

    It 'drops the bonus files a game page carries alongside the builds' {
        # Invizimals ships an "AR Cards.zip"; no other selection phase knows to reject it.
        $links = @((New-Link 'Invizimals The Alliance [PCSA00137] [USA] [Vita3k].zip'),
                   (New-Link 'Invizimals The Alliance [PCSA00137] [USA] [NoNpDrm].zip'),
                   (New-Link 'AR Cards.zip'))
        $r = @(Select-DownloadLinks -Links $links -PlatformSlug 'vita' -VitaBuild 'emu')
        $r.Count    | Should -Be 1
        $r[0].Label | Should -Match 'Vita3k'
    }

    It 'leaves the choice to the usual rules under "any"' {
        $r = @(Select-DownloadLinks -Links $script:Pair -PlatformSlug 'vita' -VitaBuild 'any')
        $r.Count    | Should -Be 1
        $r[0].Label | Should -BeExactly $script:Pair[0].Label   # first after the shared phases
    }

    It 'still applies the region and language preferences within the chosen build' {
        $links = @((New-Link 'Game (Europe)[vita3k].zip'),
                   (New-Link 'Game (USA)[vita3k].zip'),
                   (New-Link 'Game (USA)[NoNpDrm].zip'))
        $r = @(Select-DownloadLinks -Links $links -PlatformSlug 'vita' -VitaBuild 'emu')
        $r.Count    | Should -Be 1
        $r[0].Label | Should -BeExactly 'Game (USA)[vita3k].zip'
    }

    It 'does not let a Vita build survive the demo filter' {
        $links = @((New-Link 'Game (USA) (Demo)[vita3k].zip'), (New-Link 'Game (USA)[vita3k].zip'))
        (Select-DownloadLinks -Links $links -PlatformSlug 'vita' -VitaBuild 'emu')[0].Label |
            Should -BeExactly 'Game (USA)[vita3k].zip'
    }

    It 'never touches a non-Vita platform' {
        # The markers are meaningless elsewhere, so the slug gates the whole phase.
        $links = @((New-Link 'Game (USA) Disc 1 vita3k.7z'), (New-Link 'Game (USA).7z'))
        $r = @(Select-DownloadLinks -Links $links -PlatformSlug 'ps2-iso' -VitaBuild 'emu')
        $r[0].Label | Should -BeExactly 'Game (USA) Disc 1 vita3k.7z'   # unchanged: first wins
    }

    It 'behaves exactly as before when no platform is supplied' {
        $links = @((New-Link 'Game (Europe).7z'), (New-Link 'Game (USA).7z'))
        (Select-DownloadLinks -Links $links)[0].Label | Should -BeExactly 'Game (USA).7z'
    }
}

Describe 'Region detection' {

    It 'reads the region out of a real Repo slug' {
        Get-RgtRegions 'https://retrogametalk.com/repo/ps2-iso/shin-megami-tensei-persona-3-fes-usa-2/' '' | Should -Contain 'usa'
        Get-RgtRegions 'https://retrogametalk.com/repo/ps2-iso/shin-megami-tensei-persona-3-europe/' ''   | Should -Contain 'europe'
        Get-RgtRegions 'https://retrogametalk.com/repo/ps2-iso/persona-3-fes-japan/' ''                   | Should -Contain 'japan'
    }

    It 'reads the region out of the title when the slug is silent' {
        Get-RgtRegions '' 'Some Game (Korea)' | Should -Contain 'korea'
        Get-RgtRegions '' 'Some Game (World)' | Should -Contain 'world'
    }

    It 'treats PAL as Europe' {
        Get-RgtRegions '' 'Some Game (PAL)' | Should -Contain 'europe'
    }

    It 'does not invent a region from an unrelated word' {
        # 'usa' inside 'Yakusa' must not read as the USA region.
        @(Get-RgtRegions 'https://retrogametalk.com/repo/ps2-iso/yakusa/' 'Yakusa') | Should -Not -Contain 'usa'
    }

    It 'returns nothing when no region is stated' {
        @(Get-RgtRegions 'https://retrogametalk.com/repo/ps2-iso/some-game/' 'Some Game').Count | Should -Be 0
    }
}

Describe 'Result selection' {

    BeforeAll {
        $script:Fixture = @(Get-RgtResultsFromHtml (Get-Fixture 'search-results.html'))
    }

    It 'prefers the base game over an edition, against the real result set' {
        # The fixture holds FES, Spanish, Japan, UNDUB and hack variants alongside the base.
        $pick = Select-RgtResult -Results $script:Fixture -Query 'Persona 3' -Region ''
        $pick.Title | Should -BeExactly 'Shin Megami Tensei: Persona 3'
        $pick.Url   | Should -BeExactly 'https://retrogametalk.com/repo/ps2-iso/shin-megami-tensei-persona-3-usa/'
    }

    It 'honours an explicitly requested edition' {
        $pick = Select-RgtResult -Results $script:Fixture -Query 'Persona 3 FES' -Region ''
        $pick.Title | Should -Match 'FES'
    }

    It 'honours a requested region' {
        $pick = Select-RgtResult -Results $script:Fixture -Query 'Persona 3' -Region 'europe'
        (Get-RgtRegions $pick.Url $pick.Title) | Should -Contain 'europe'
    }

    It 'avoids hacks when a clean release exists' {
        $pick = Select-RgtResult -Results $script:Fixture -Query 'Persona 3' -Region ''
        $pick.Url | Should -Not -Match 'hack'
    }

    It 'returns the only candidate without scoring it' {
        $one = @([PSCustomObject]@{ Title = 'Solo'; Url = 'https://retrogametalk.com/repo/ps2-iso/solo/'; Platform = 'ps2-iso' })
        (Select-RgtResult -Results $one -Query 'anything' -Region '').Title | Should -BeExactly 'Solo'
    }

    It 'returns null for an empty result set' {
        Select-RgtResult -Results @() -Query 'x' -Region '' | Should -BeNullOrEmpty
    }
}

Describe 'Failure classification' {

    It 'names a 403 as a server-side gate' {
        (Get-RomFailureReason 'The remote server returned an error: (403) Forbidden.').Code | Should -BeExactly 'rgt-forbidden'
    }

    It 'names rate limiting' {
        (Get-RomFailureReason 'The remote server returned an error: (429) Too Many Requests.').Code | Should -BeExactly 'rgt-ratelimited'
    }

    It 'names a server error' {
        (Get-RomFailureReason 'The remote server returned an error: (503) Service Unavailable.').Code | Should -BeExactly 'rgt-server-error'
    }

    It 'names a timeout' {
        (Get-RomFailureReason 'The operation has timed out').Code | Should -BeExactly 'rgt-timeout'
    }

    It 'names a DNS or connection failure' {
        (Get-RomFailureReason 'The remote name could not be resolved').Code | Should -BeExactly 'rgt-unreachable'
    }

    It 'falls back to a generic search error' {
        (Get-RomFailureReason 'something else entirely').Code | Should -BeExactly 'search-error'
    }

    It 'always returns text for the user' {
        foreach ($m in @('403 Forbidden', '429', '500', 'timed out', 'could not be resolved', 'weird')) {
            (Get-RomFailureReason $m).Text | Should -Not -BeNullOrEmpty
        }
    }
}

