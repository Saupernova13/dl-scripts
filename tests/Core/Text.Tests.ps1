BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'ConvertTo-DlMatchKey' {
    It 'decodes, lowercases and collapses punctuation' -TestCases @(
        @{ Text = 'Re:Zero - Starting Life'; Expected = 're zero starting life' }
        @{ Text = 'Tom &amp; Jerry'; Expected = 'tom jerry' }
        @{ Text = "  Caf$([char]0xE9)   Society!! "; Expected = "caf$([char]0xE9) society" }
        @{ Text = 'Spider-Man: No Way Home'; Expected = 'spider man no way home' }
    ) {
        (InModuleScope DlScripts -Parameters @{ Text = $Text } { ConvertTo-DlMatchKey -Text $Text }) | Should -Be $Expected
    }

    It 'drops only a trailing year with -DropYear' {
        (InModuleScope DlScripts { ConvertTo-DlMatchKey -Text 'Dune (2021)' -DropYear }) | Should -Be 'dune'
        (InModuleScope DlScripts { ConvertTo-DlMatchKey -Text 'Dune (2021)' }) | Should -Be 'dune 2021'
        (InModuleScope DlScripts { ConvertTo-DlMatchKey -Text '2012 (2009)' -DropYear }) | Should -Be '2012'
    }
}

Describe 'ConvertTo-DlSafeName' {
    It 'replaces colons and strips invalid characters' -TestCases @(
        @{ Text = 'Re: Zero'; Expected = 'Re - Zero' }
        @{ Text = 'What/If?*"<>|'; Expected = 'WhatIf' }
        @{ Text = "tab`there`nnewline"; Expected = 'tab here newline' }
        @{ Text = 'Trailing dots...  '; Expected = 'Trailing dots' }
    ) {
        (InModuleScope DlScripts -Parameters @{ Text = $Text } { ConvertTo-DlSafeName -Text $Text }) | Should -Be $Expected
    }

    It 'cuts to 150 characters without leaving a trailing space' {
        $name = InModuleScope DlScripts { ConvertTo-DlSafeName -Text (('a' * 149) + ' b') }
        $name | Should -Be ('a' * 149)
        (InModuleScope DlScripts { (ConvertTo-DlSafeName -Text ('x' * 400)).Length }) | Should -Be 150
    }

    It 'throws when nothing usable is left' {
        { InModuleScope DlScripts { ConvertTo-DlSafeName -Text '...' } } | Should -Throw '*nothing usable*'
        { InModuleScope DlScripts { ConvertTo-DlSafeName -Text '' } } | Should -Throw "*nothing usable*"
    }
}

Describe 'Formatting' {
    It 'formats bytes' -TestCases @(
        @{ Bytes = 0; Expected = '0 B' }
        @{ Bytes = 512; Expected = '512 B' }
        @{ Bytes = 12595; Expected = '12.3 KB' }
        @{ Bytes = 47815065; Expected = '45.6 MB' }
        @{ Bytes = 1321528398; Expected = '1.23 GB' }
        @{ Bytes = 2308974418329; Expected = '2.10 TB' }
    ) {
        (InModuleScope DlScripts -Parameters @{ Bytes = $Bytes } { Format-DlBytes -Bytes $Bytes }) | Should -Be $Expected
    }

    It 'formats speed' {
        (InModuleScope DlScripts { Format-DlSpeed -BytesPerSecond 2097152 }) | Should -Be '2.0 MB/s'
    }

    It 'formats durations' -TestCases @(
        @{ Seconds = 42; Expected = '42s' }
        @{ Seconds = 243; Expected = '4m 03s' }
        @{ Seconds = 3900; Expected = '1h 05m' }
        @{ Seconds = -5; Expected = '0s' }
    ) {
        (InModuleScope DlScripts -Parameters @{ Seconds = $Seconds } { Format-DlDuration -Seconds $Seconds }) | Should -Be $Expected
    }
}

Describe 'ConvertFrom-DlSize' {
    It 'parses sizes' -TestCases @(
        @{ Text = '242 MB'; Expected = 253755392 }
        @{ Text = '1.5 GiB'; Expected = 1610612736 }
        @{ Text = '700KB'; Expected = 716800 }
        @{ Text = '3,5 GB'; Expected = 3758096384 }
        @{ Text = '1,024 MB'; Expected = 1073741824 }
        @{ Text = '5'; Expected = 5 }
        @{ Text = '5 B'; Expected = 5 }
    ) {
        (InModuleScope DlScripts -Parameters @{ Text = $Text } { ConvertFrom-DlSize -Text $Text }) | Should -Be $Expected
    }

    It 'throws on garbage' {
        { InModuleScope DlScripts { ConvertFrom-DlSize -Text 'lots' } } | Should -Throw "*not a size*"
    }
}

Describe 'Get-DlClosestMatch' {
    It 'finds a near typo and ignores a far word' {
        (InModuleScope DlScripts { Get-DlClosestMatch -Text 'mnga' -Candidates @('manga', 'tv') }) | Should -Be 'manga'
        (InModuleScope DlScripts { Get-DlClosestMatch -Text 'zzzzzz' -Candidates @('manga', 'tv') }) | Should -BeNullOrEmpty
    }
}

Describe 'Get-DlReleaseToken' {
    It 'splits a release name into lowercase words without years or filler' {
        $tokens = InModuleScope DlScripts { Get-DlReleaseToken -Name 'The.Film.1988.1080p.BluRay.x264-[YTS.MX].eng.srt' }
        $tokens | Should -Be @('film', '1080p', 'bluray', 'x264', 'yts', 'mx')
    }
}
