# Starting the same rom option twice must give one job. The three starters are mocked to save a job of the real
# state shape; the lookup (Find-RomOpenJob) and the job store are real.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Start-It {
        param($Option, [string]$VitaBuild = 'any', [string]$To = '')
        InModuleScope DlScripts -Parameters @{ Option = $Option; Root = $script:Library; VitaBuild = $VitaBuild; To = $To } {
            $request = [pscustomobject]@{ Root = $(if ($To) { 'PS5 switch' } else { $Root }); Slug = 'ps2-iso'; Platform = 'ps2'; VitaBuild = $VitaBuild; Plan = [pscustomobject]@{ Folder = 'switch' }; To = $To }
            Start-RomOption -Option $Option -Request $request -Context @{}
        }
    }
    function script:New-Option {
        param([string]$Source, $Raw)
        [pscustomobject]@{ index = 0; source = $Source; title = 'Kingdom Hearts II'; detail = 'd'; picked = $false; Raw = $Raw }
    }
}

Describe 'Start-RomOption with an unfinished job' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'roms'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        Mock -ModuleName DlScripts Start-DlJob { }
        # The state fields are those Start-RomWebJob, Start-RomPs2Job and Start-RomTelegramJob save.
        InModuleScope DlScripts {
            Mock Start-RomWebJob {
                $build = if ($Request.VitaBuild -ne 'any') { $Request.VitaBuild } else { '' }
                New-DlJob -Tool 'rom' -Title $Option.title -Destination (Join-Path $Request.Root 'ps2') -Unit bytes -State @{ kind = 'web'; sourceUrl = $Option.Raw.Url; build = $build; items = @() }
            }
            Mock Start-RomPs2Job {
                New-DlJob -Tool 'rom' -Title $Option.title -Destination (Join-Path $Request.Root 'ps2') -Unit bytes -State @{ kind = 'torrent'; filePath = $Option.Raw.Path }
            }
            Mock Assert-RomQbitRunning { }
            Mock Get-RomTorrentFile { @{ Path = 'x.torrent' } }
            Mock Start-RomTelegramJob {
                New-DlJob -Tool 'rom' -Title $Result.Title -Destination (Join-Path $Request.Root 'switch') -Unit bytes -State @{ kind = 'telegram'; command = $Result.DownloadCmd }
            }
        }
        $script:Web = New-Option 'rgt' ([pscustomobject]@{ Url = 'https://repo/kh2-a'; Platform = 'ps2-iso'; Title = 'Kingdom Hearts II' })
        $script:Ps2 = New-Option 'ps2torrent' ([pscustomobject]@{ Path = 'KH2/Kingdom Hearts II (USA).iso'; Title = 'Kingdom Hearts II' })
        $script:Tg = New-Option 'telegram' ([pscustomobject]@{ Title = 'Kingdom Hearts II'; DownloadCmd = '/download1' })
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'returns the first job and creates none for <Name>' -TestCases @(
        @{ Name = 'rgt'; Option = 'Web'; Starter = 'Start-RomWebJob' }
        @{ Name = 'ps2torrent'; Option = 'Ps2'; Starter = 'Start-RomPs2Job' }
        @{ Name = 'telegram'; Option = 'Tg'; Starter = 'Start-RomTelegramJob' }
    ) {
        $option = Get-Variable -Name $Option -Scope Script -ValueOnly
        $first = Start-It -Option $option
        (Start-It -Option $option).id | Should -Be $first.id
        Should -Invoke -ModuleName DlScripts $Starter -Times 1 -Exactly
        (InModuleScope DlScripts { @(Get-DlJobList).Count }) | Should -Be 1
    }

    It 'starts its own job for the same title with another file path' {
        $first = Start-It -Option $script:Ps2
        $other = New-Option 'ps2torrent' ([pscustomobject]@{ Path = 'KH2/Kingdom Hearts II (Europe).iso' })
        (Start-It -Option $other).id | Should -Not -Be $first.id
    }

    It 'starts its own job for another page or another bot command' {
        $first = Start-It -Option $script:Web
        (Start-It -Option (New-Option 'rgt' ([pscustomobject]@{ Url = 'https://repo/kh2-b'; Platform = 'ps2-iso' }))).id | Should -Not -Be $first.id
        $tg = Start-It -Option $script:Tg
        (Start-It -Option (New-Option 'telegram' ([pscustomobject]@{ Title = 'KH2'; DownloadCmd = '/download2' }))).id | Should -Not -Be $tg.id
    }

    It 'starts its own job for another Vita build and joins one that fits' {
        $page = [pscustomobject]@{ Url = 'https://repo/vita'; Platform = 'ps2-iso'}
        $first = Start-It -Option (New-Option 'rgt' $page) -VitaBuild 'emu'
        (Start-It -Option (New-Option 'rgt' $page) -VitaBuild 'console').id | Should -Not -Be $first.id
        (Start-It -Option (New-Option 'rgt' $page) -VitaBuild 'emu').id | Should -Be $first.id
    }

    It 'matches a PS5 request only against PS5 jobs' {
        InModuleScope DlScripts {
            Mock Import-DlPs5Tools { }
            Mock Get-DlPs5Address { 'console' }
            Mock Get-RomTorrentFile { @{ Path = 'x.torrent' } }
            Mock Start-RomPs5Job {
                New-DlJob -Tool 'rom' -Title $Result.Title -Destination 'PS5 switch' -Unit bytes -State @{ kind = 'ps5'; command = $Result.DownloadCmd }
            }
        }
        $local = Start-It -Option $script:Tg
        $ps5 = New-Option 'ps5' $script:Tg.Raw
        $first = Start-It -Option $ps5 -To 'ps5'
        $first.id | Should -Not -Be $local.id
        (Start-It -Option $ps5 -To 'ps5').id | Should -Be $first.id
        (Start-It -Option $script:Tg).id | Should -Be $local.id
        Should -Invoke -ModuleName DlScripts Start-RomPs5Job -Times 1 -Exactly
    }

    It 'starts a new job after the first one failed' {
        $first = Start-It -Option $script:Ps2
        InModuleScope DlScripts -Parameters @{ Id = $first.id } { Complete-DlJob -Job (Get-DlJobRecord -Id $Id) -Status failed -Message 'boom' }
        (Start-It -Option $script:Ps2).id | Should -Not -Be $first.id
    }
}
