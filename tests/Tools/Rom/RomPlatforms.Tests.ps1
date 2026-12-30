# Tests for Tools/Rom/RomPlatforms.ps1 (platform, folder and bot tables, source routing) and the strict bot
# result pick in RomSelect.ps1. Bot replies are the real captures under tests/fixtures/telegram/.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name 'Select-*', 'Get-Rom*', 'Resolve-Rom*', 'Read-NswtlReply', 'Get-Ps2*', 'ConvertTo-RomMatchText', 'Test-RomPhrase', 'Get-RgtRegions', 'Get-RgtPlatformSlug'
    Mock -ModuleName DlScripts Write-DlLog { }

    function script:Get-FixtureReply {
        param([string]$Name)
        Read-NswtlReply -Text (Get-DlFixture -Area telegram -Name $Name -Raw) -Platform 'psvita'
    }
}

Describe 'Picking from bot results' {

    It 'takes the base game over its demo and sequels' {
        $r = (Get-FixtureReply 'results-danganronpa.txt').Results
        (Select-TgResult -Results $r -Query 'Danganronpa').Title | Should -BeExactly 'Danganronpa - Trigger Happy Havoc'
        (Select-TgResult -Results $r -Query 'Danganronpa V3').Title | Should -BeExactly 'Danganronpa V3 - Killing Harmony'
    }

    It 'goes through Select-RgtResult (the demo is demoted by its scorer)' {
        $r = (Get-FixtureReply 'results-danganronpa.txt').Results
        $direct = Select-RgtResult -Results $r -Query 'Danganronpa V3' -Region ''
        (Select-TgResult -Results $r -Query 'Danganronpa V3').DownloadCmd | Should -Be $direct.DownloadCmd
    }

    It 'prefers a game over its update or DLC listing' {
        $r = (Get-FixtureReply 'results-3ds.txt').Results
        (Select-TgResult -Results $r -Query 'Zelda').Title | Should -Not -Match '\bUpdate\b'
    }

    It 'still takes an update when the query asks for one, or nothing else is left' {
        $r = (Get-FixtureReply 'results-3ds.txt').Results
        (Select-TgResult -Results $r -Query 'Zelda Tri Force Heroes Update').Title | Should -Match 'Update'
        $only = @($r | Where-Object { $_.Title -match 'Update' })
        (Select-TgResult -Results $only -Query 'Zelda').Title | Should -Match 'Update'
    }

    It 'refuses a fuzzy hit that lacks a query word (Halo 3 is not Halo Reach)' {
        $r = @([PSCustomObject]@{ Title = 'Halo -Reach'; Url = '/download1'; DownloadCmd = '/download1'; Truncated = $false })
        Select-TgResult -Results $r -Query 'Halo 3' | Should -BeNullOrEmpty
    }

    It 'lets a cut-short title through on half the query words' {
        $r = @([PSCustomObject]@{ Title = 'Danganronpa Another Episode - Ultra Despair G'; Url = '/download378'; DownloadCmd = '/download378'; Truncated = $true })
        (Select-TgResult -Results $r -Query 'Danganronpa Another Episode Ultra Despair Girls').DownloadCmd | Should -Be '/download378'
    }

    It 'returns null for no results' {
        Select-TgResult -Results @() -Query 'x' | Should -BeNullOrEmpty
    }

    It 'refuses the bot''s fuzzy match when it is the wrong game (live Halo 3 reply)' {
        $r = (Get-FixtureReply 'results-xbox360.txt').Results
        Select-TgResult -Results $r -Query 'Halo 3' | Should -BeNullOrEmpty
    }
}


Describe 'Platform and bot tables' {

    It 'gives every platform alias a folder and a bot' {
        InModuleScope DlScripts {
            foreach ($alias in $script:ROM_TELEGRAM_ALIASES.Keys) {
                $key = $script:ROM_TELEGRAM_ALIASES[$alias]
                $script:ROM_TELEGRAM_FOLDERS.ContainsKey($key) | Should -BeTrue -Because "'$alias' -> '$key' needs a folder"
                $script:ROM_TELEGRAM_BOTS.ContainsKey($key) | Should -BeTrue -Because "'$key' needs a default bot"
            }
        }
    }

    It 'names the EmuDeck folders for the Telegram-only consoles' {
        $expected = @{ switch = 'switch'; '3ds' = 'n3ds'; ps3 = 'ps3'; ps4 = 'ps4'; ps5 = 'ps5'; xbox360 = 'xbox360'; xbox = 'xbox'; wiiu = 'wiiu' }
        foreach ($platform in $expected.Keys) {
            Get-RomFolder -Platform $platform | Should -Be $expected[$platform] -Because $platform
        }
    }

    It 'agrees with the Repo folder table on the shared consoles' {
        foreach ($alias in 'ps2', 'psx', 'ps1', 'psp', 'vita', 'nds', 'wii', 'gc', 'gamecube', 'dreamcast') {
            $slug = Get-RgtPlatformSlug -Alias $alias
            Get-RomFolder -Slug $slug -Platform $alias | Should -Be (Get-RomFolder -Platform $alias) -Because $alias
        }
    }

    It 'resolves the documented aliases' {
        Resolve-RomTelegramKey -Platform 'NSW' | Should -Be 'switch'
        Resolve-RomTelegramKey -Platform 'ns' | Should -Be 'switch'
        Resolve-RomTelegramKey -Platform 'n3ds' | Should -Be '3ds'
        Resolve-RomTelegramKey -Platform 'x360' | Should -Be 'xbox360'
        Resolve-RomTelegramKey -Platform 'ps1' | Should -Be 'psx'
        Resolve-RomTelegramKey -Platform 'ps2-iso' | Should -Be 'ps2'
        Resolve-RomTelegramKey -Platform 'n64' | Should -BeNullOrEmpty
        Resolve-RomTelegramKey -Platform '' | Should -BeNullOrEmpty
    }

    It 'falls back to the platform as typed, then roms, for a console without a table row' {
        Get-RomFolder -Platform 'Foo' | Should -Be 'foo'
        Get-RomFolder | Should -Be 'roms'
    }

    It 'uses the built-in bots, sharing one for Wii and Wii U' {
        Get-RomBotName -Key 'vita' | Should -Be 'PSVita_library_bot'
        Get-RomBotName -Key 'wii' | Should -Be 'Wii_library_bot'
        Get-RomBotName -Key 'wiiu' | Should -Be 'Wii_library_bot'
        Get-RomBotName -Key 'xbox360' | Should -Be 'Xbox360_library_bot'
        Get-RomBotName -Key 'nope' | Should -BeNullOrEmpty
    }

    It 'lets rom.telegramBots override a bot, by any alias, and falls back for the rest' {
        $config = [pscustomobject]@{ vita = '@NewVita_bot'; ns = 'NewSwitch_bot'; ps1 = 'NewPsx_bot'; ps4 = '  ' }
        Get-RomBotName -Key 'vita' -Overrides $config | Should -Be 'NewVita_bot'
        Get-RomBotName -Key 'switch' -Overrides $config | Should -Be 'NewSwitch_bot'
        Get-RomBotName -Key 'psx' -Overrides $config | Should -Be 'NewPsx_bot'
        Get-RomBotName -Key 'ps4' -Overrides $config | Should -Be 'PS4_libr_bot'
        Get-RomBotName -Key 'ps3' -Overrides $config | Should -Be 'PS3_libr_bot'
        Get-RomBotName -Key 'vita' -Overrides @{ vita = 'FromHashtable_bot' } | Should -Be 'FromHashtable_bot'
        Get-RomBotName -Key 'vita' -Overrides ([pscustomobject]@{}) | Should -Be 'PSVita_library_bot'
    }

    It 'reads the override from the real config shape' {
        $config = '{ "vita": "Cfg_bot" }' | ConvertFrom-Json
        Get-RomBotName -Key 'vita' -Overrides $config | Should -Be 'Cfg_bot'
    }
}

Describe 'Source routing' {

    It 'auto sends Telegram-only consoles straight to Telegram' {
        foreach ($platform in 'switch', 'nsw', '3ds', 'ps3', 'ps4', 'ps5', 'xbox360', 'x360', 'xbox', 'wiiu') {
            $plan = Resolve-RomSourcePlan -Source 'auto' -Platform $platform
            $plan.Primary | Should -Be 'telegram' -Because $platform
            $plan.Error | Should -BeNullOrEmpty -Because $platform
            $plan.Bot | Should -Not -BeNullOrEmpty -Because $platform
        }
        (Resolve-RomSourcePlan -Platform 'ns').Folder | Should -Be 'switch'
        (Resolve-RomSourcePlan -Platform '3ds').Folder | Should -Be 'n3ds'
    }

    It 'auto tries the Repo first elsewhere, falling back to Telegram when a bot exists' {
        foreach ($platform in 'vita', 'ps2', 'psp', 'psx', 'ps1', 'nds', 'wii', 'gc', 'gamecube', 'dreamcast') {
            $plan = Resolve-RomSourcePlan -Source 'auto' -Platform $platform
            $plan.Primary | Should -Be 'rgt' -Because $platform
            $plan.Fallback | Should -BeTrue -Because $platform
            $plan.Bot | Should -Not -BeNullOrEmpty -Because $platform
        }
    }

    It 'skips the fallback, with a reason, when it cannot apply' {
        $plan = Resolve-RomSourcePlan -Platform 'vita' -FallbackEnabled $false
        $plan.Fallback | Should -BeFalse
        $plan.FallbackSkip | Should -Be 'disabled'
        $plan = Resolve-RomSourcePlan -Platform ''
        $plan.Primary | Should -Be 'rgt'
        $plan.FallbackSkip | Should -Be 'no-platform'
        $plan = Resolve-RomSourcePlan -Platform 'n64'
        $plan.Primary | Should -Be 'rgt'
        $plan.Fallback | Should -BeFalse
        $plan.FallbackSkip | Should -Be 'no-bot'
    }

    It '--source rgt never falls back, and refuses a Telegram-only console' {
        $plan = Resolve-RomSourcePlan -Source 'rgt' -Platform 'vita'
        $plan.Primary | Should -Be 'rgt'
        $plan.Fallback | Should -BeFalse
        (Resolve-RomSourcePlan -Source 'rgt' -Platform 'switch').Error | Should -Match 'only served by the Telegram'
    }

    It '--source telegram needs a platform with a bot' {
        $plan = Resolve-RomSourcePlan -Source 'telegram' -Platform 'vita'
        $plan.Primary | Should -Be 'telegram'
        $plan.Error | Should -BeNullOrEmpty
        $plan.Bot | Should -Be 'PSVita_library_bot'
        (Resolve-RomSourcePlan -Source 'telegram' -Platform '').Error | Should -Match 'needs --platform'
        (Resolve-RomSourcePlan -Source 'telegram' -Platform 'n64').Error | Should -Match 'needs --platform'
    }

    It 'honours a configured bot in the plan' {
        $plan = Resolve-RomSourcePlan -Source 'telegram' -Platform 'vita' -Overrides ([pscustomobject]@{ vita = 'Other_bot' })
        $plan.Bot | Should -Be 'Other_bot'
    }

    It 'can resolve the console from a Repo slug when --platform was not given' {
        $plan = Resolve-RomSourcePlan -Platform '' -ResolvedSlug 'ps2-iso'
        $plan.TgKey | Should -Be 'ps2'
        $plan.Fallback | Should -BeTrue
    }
}
