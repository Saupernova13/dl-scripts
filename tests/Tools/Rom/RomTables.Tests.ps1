# Tests for Tools/Rom/RomTables.ps1 - the tables and vocabulary helpers every rom matcher shares.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Resolve-RomRegion', 'Get-RomRegionRank', 'Resolve-VitaBuild', 'Get-VitaLink*', 'Test-RomPhrase', 'Get-RgtRegions'
    InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
}

Describe 'Tables: one table per concept' {

    It 'covers every console the tool advertises with at least one ROM extension' {
        InModuleScope DlScripts {
            foreach ($ext in '.cdi', '.gdi', '.md', '.gen', '.sms', '.gg', '.ws', '.fds', '.32x', '.vpk', '.adf', '.ngp', '.d88', '.rvz', '.wbfs', '.gcm', '.cso') {
                $script:ROM_EXTS | Should -Contain $ext
            }
        }
    }

    It 'keeps ROM extensions lowercase, dotted and unique, and never lists a container' {
        InModuleScope DlScripts {
            foreach ($ext in $script:ROM_EXTS) { $ext | Should -Match '^\.[a-z0-9]+$' }
            ($script:ROM_EXTS | Select-Object -Unique).Count | Should -Be $script:ROM_EXTS.Count
            foreach ($ext in '.zip', '.7z', '.rar') { $script:ROM_EXTS | Should -Not -Contain $ext }
        }
    }

    It 'rejects every non-retail marker and no ordinary retail title' {
        InModuleScope DlScripts {
            foreach ($word in 'Demo', 'Trial', 'Sampler', 'Preview', 'Beta', 'Proto', 'Prototype', 'Sample', 'Kiosk', 'Promo') {
                "Some Game ($word)" | Should -Match $script:ROM_DEMO_RX
            }
            'Trade Demo' | Should -Match $script:ROM_DEMO_RX
            foreach ($title in 'Shin Megami Tensei: Persona 3 FES (USA)', 'Chrono Trigger (USA)', 'Metal Gear Solid 3 - Subsistence (USA) (Disc 1)') {
                $title | Should -Not -Match $script:ROM_DEMO_RX
            }
        }
    }

    It 'gives every Vita build a label and points the Vita slug at the psvita folder' {
        InModuleScope DlScripts {
            foreach ($build in $script:VITA_BUILD_EMU, $script:VITA_BUILD_CONSOLE, $script:VITA_BUILD_ANY) {
                $script:VITA_BUILD_LABELS[$build] | Should -Not -BeNullOrEmpty
            }
            (Get-RomConsole -Slug $script:VITA_SLUG).Folder | Should -BeExactly 'psvita'
        }
    }

    It 'never lets the two Vita build patterns match the same marker' {
        InModuleScope DlScripts {
            foreach ($marker in 'vita3k', 'Vita3K', 'Vita3k') {
                $marker | Should -Match $script:VITA_EMU_RX
                $marker | Should -Not -Match $script:VITA_CONSOLE_RX
            }
            foreach ($marker in 'NoNpDrm', 'NoNpDRM', 'nonpdrm', 'NoNPDrm', 'MaiDump') {
                $marker | Should -Match $script:VITA_CONSOLE_RX
                $marker | Should -Not -Match $script:VITA_EMU_RX
            }
        }
    }
}

Describe 'Region helpers' {

    It 'resolves every documented --region synonym' {
        foreach ($alias in 'usa', 'us', 'ntsc-u', 'ntscu', 'america', 'american') { Resolve-RomRegion -Region $alias | Should -BeExactly 'usa' }
        foreach ($alias in 'europe', 'eu', 'pal', 'uk', 'england') { Resolve-RomRegion -Region $alias | Should -BeExactly 'europe' }
        foreach ($alias in 'japan', 'jp', 'ntsc-j', 'jpn') { Resolve-RomRegion -Region $alias | Should -BeExactly 'japan' }
        Resolve-RomRegion -Region 'korea' | Should -BeExactly 'korea'
        Resolve-RomRegion -Region 'world' | Should -BeExactly 'world'
    }

    It 'is case-insensitive, tolerates padding and returns empty for an unknown or missing region' {
        Resolve-RomRegion -Region '  USA  ' | Should -BeExactly 'usa'
        Resolve-RomRegion -Region 'PAL' | Should -BeExactly 'europe'
        Resolve-RomRegion -Region 'atlantis' | Should -BeExactly ''
        Resolve-RomRegion -Region '' | Should -BeExactly ''
        Resolve-RomRegion -Region $null | Should -BeExactly ''
    }

    It 'ranks the requested region above everything else, then by preference, unknown last' {
        Get-RomRegionRank -Regions @('japan') -Requested 'japan' | Should -Be 0
        (Get-RomRegionRank -Regions @('japan') -Requested 'japan') | Should -BeLessThan (Get-RomRegionRank -Regions @('usa') -Requested 'japan')
        $usa = Get-RomRegionRank -Regions @('usa') -Requested ''
        $world = Get-RomRegionRank -Regions @('world') -Requested ''
        $europe = Get-RomRegionRank -Regions @('europe') -Requested ''
        $japan = Get-RomRegionRank -Regions @('japan') -Requested ''
        $usa | Should -BeLessThan $world
        $world | Should -BeLessThan $europe
        $europe | Should -BeLessThan $japan
        (Get-RomRegionRank -Regions @() -Requested '') | Should -BeGreaterThan (Get-RomRegionRank -Regions @('korea') -Requested '')
    }

    It 'maps canonical regions onto PCSX2 region codes' {
        InModuleScope DlScripts {
            $script:PS2_REGION_CODES['usa'] | Should -BeExactly 'NTSC-U'
            $script:PS2_REGION_CODES['europe'] | Should -BeExactly 'PAL'
            $script:PS2_REGION_CODES['japan'] | Should -BeExactly 'NTSC-J'
        }
    }

    It 'agrees with the Repo scraper on region names' {
        Get-RgtRegions 'https://retrogametalk.com/repo/ps2-iso/game-usa/' '' | Should -Contain (Resolve-RomRegion -Region 'usa')
    }

    It 'matches a phrase only on a word boundary' {
        Test-RomPhrase -NormText 'persona 3 fes' -Phrase 'fes' | Should -BeTrue
        Test-RomPhrase -NormText 'fest of fun' -Phrase 'fes' | Should -BeFalse
    }
}

Describe 'PS Vita build helpers' {

    It 'resolves every documented --vita synonym' {
        foreach ($alias in 'emu', 'emulator', 'vita3k', 'vita-3k', '3k') { Resolve-VitaBuild -Build $alias | Should -BeExactly 'emu' }
        foreach ($alias in 'console', 'hardware', 'hw', 'real', 'handheld', 'nonpdrm', 'no-npdrm') { Resolve-VitaBuild -Build $alias | Should -BeExactly 'console' }
        foreach ($alias in 'any', 'both', 'either') { Resolve-VitaBuild -Build $alias | Should -BeExactly 'any' }
        Resolve-VitaBuild -Build '  Vita3K ' | Should -BeExactly 'emu'
        Resolve-VitaBuild -Build 'ps4' | Should -BeExactly ''
        Resolve-VitaBuild -Build '' | Should -BeExactly ''
    }

    It 'reads the build out of every filename shape the live catalogue uses' {
        $emu = 'Danganronpa V3 (USA)(PCSE01100)[vita3k].zip', 'Hitman GO - Definitive Edition (PCSE00846) (NTSC) (Vita3k).zip', 'A Hole New World [PCSE01095] [USA] [Vita3k].zip'
        foreach ($label in $emu) { Get-VitaLinkBuild -Label $label | Should -BeExactly 'emu' -Because $label }
        $console = 'Danganronpa V3 (USA)(PCSE01100)[NoNpDrm].zip', 'A-men [PCSE00232] [USA] [NoNpDRM].zip', 'Sparkle 2 (USA)(NoNPDrm)(PCSE00454).7z', '#KILLALLZOMBIES [PCSE00965] [USA] [nonpdrm].zip'
        foreach ($label in $console) { Get-VitaLinkBuild -Label $label | Should -BeExactly 'console' -Because $label }
    }

    It 'refuses to guess at an unmarked file' {
        Get-VitaLinkBuild -Label 'Miku Miku Hockey (Japan).zip' | Should -BeExactly ''
        Get-VitaLinkBuild -Label 'AR Cards.zip' | Should -BeExactly ''
        Get-VitaLinkBuild -Label '' | Should -BeExactly ''
    }

    It 'reports the build of a whole link set, and none for a mixed or empty one' {
        $emuLink = [pscustomobject]@{ Label = 'Game (USA)[vita3k].zip' }
        $consoleLink = [pscustomobject]@{ Label = 'Game (USA)[NoNpDrm].zip' }
        Get-VitaLinksBuild -Links @($emuLink) | Should -BeExactly 'emu'
        Get-VitaLinksBuild -Links @($consoleLink) | Should -BeExactly 'console'
        Get-VitaLinksBuild -Links @($emuLink, $consoleLink) | Should -BeExactly ''
        Get-VitaLinksBuild -Links @() | Should -BeExactly ''
    }
}
