# Tests for Tools/Rom/RomWorker.ps1 and RomWorkerTorrent.ps1 - the rom job worker, end to end through the job
# store. Folders and the job store are real (a temp data root); qBittorrent, the HTTP download, Steam and 7-Zip
# are mocked.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Mock -ModuleName DlScripts Write-DlLog { }
    Mock -ModuleName DlScripts Get-DlQBittorrentUrl { 'http://q' }
    Mock -ModuleName DlScripts Test-QBittorrentRunning { $true }
    Mock -ModuleName DlScripts Sync-RomToSteam { }
    $script:TestRoot = New-DlTestRoot

    function New-TFile {
        param([string]$Path, [int]$Size = 10)
        $dir = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [System.IO.File]::WriteAllBytes($Path, [byte[]](1..$Size | ForEach-Object { 65 }))
        return $Path
    }

    # A telegram job whose torrent has already finished in staging.
    function New-TgJob {
        param([string]$Folder = 'switch', [string]$Title = 'Game Title', [bool]$Owned = $true, [bool]$NoSteam = $false, [string[]]$Files = @('Game.nsp'), [string]$Staging = '.dl-rom-torrent')
        $case = Join-Path $script:TestRoot ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $save = Join-Path (Join-Path $case $Staging) $Folder
        $content = Join-Path $save 'Game Name'
        foreach ($file in $Files) { $null = New-TFile (Join-Path $content $file) }
        $global:RomSave = $save
        $global:RomContent = $content
        $job = InModuleScope DlScripts -Parameters @{ Case = $case; Folder = $Folder; Title = $Title; Owned = $Owned; NoSteam = $NoSteam; Save = $save } {
            param($Case, $Folder, $Title, $Owned, $NoSteam, $Save)
            $state = @{ kind = 'telegram'; query = 'q'; platform = $Folder; region = ''; build = ''; noExtract = $false; noSteam = $NoSteam
                bot = 'b'; sizeText = ''; command = '/download1'; torrentFile = ''; savePath = $Save; hash = 'abc'; owned = $Owned
                installed = @(); manualNote = ''; handoff = ''; step = 'downloading' }
            New-DlJob -Tool 'rom' -Title $Title -Destination (Join-Path $Case $Folder) -Unit bytes -State $state
        }
        return $job
    }
    function New-WebJob {
        param([string[]]$Labels = @('Game (USA).iso'), [string]$Build = '', [bool]$NoExtract = $false)
        $dest = Join-Path $script:TestRoot ('web-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        InModuleScope DlScripts -Parameters @{ Dest = $dest; Labels = $Labels; Build = $Build; NoExtract = $NoExtract } {
            param($Dest, $Labels, $Build, $NoExtract)
            $items = @($Labels | ForEach-Object { @{ label = $_; url = "https://dl.example/$_"; status = 'pending'; path = '' } })
            $state = @{ kind = 'web'; query = 'q'; platform = 'ps2'; region = ''; build = $Build; noExtract = $NoExtract; noSteam = $false
                sourceUrl = 'u'; items = $items; installed = @(); manualNote = ''; handoff = ''; step = 'downloading' }
            New-DlJob -Tool 'rom' -Title 'Game' -Destination (Join-Path $Dest 'ps2') -Unit bytes -State $state
        }
    }

    function New-Ps2Job {
        param([bool]$Owned = $false)
        $dest = Join-Path $script:TestRoot ('ps2dest-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        InModuleScope DlScripts -Parameters @{ Dest = $dest; Save = $global:RomSave; Owned = $Owned } {
            param($Dest, $Save, $Owned)
            $state = @{ kind = 'torrent'; query = 'q'; platform = 'ps2'; region = ''; build = ''; noExtract = $false; noSteam = $true
                torrentFile = (Join-Path $Dest 'a.torrent'); hash = 'h1'; fileIndex = 7; filePath = 'Archive/Sony - PlayStation 2/Game (USA).iso'
                savePath = $Save; owned = $Owned; installed = @(); manualNote = ''; handoff = ''; step = 'downloading' }
            New-DlJob -Tool 'rom' -Title 'Game' -Destination (Join-Path $Dest 'ps2') -Unit bytes -Total 30 -State $state
        }
    }

    function Get-RomJobNow { param($Job) InModuleScope DlScripts -Parameters @{ Id = $Job.id } { param($Id) Get-DlJobRecord -Id $Id } }
    function Invoke-RomWorkerNow { param($Job) InModuleScope DlScripts -Parameters @{ Id = $Job.id } { param($Id) [void](Invoke-DlJobWorker -Id $Id) } }
}

AfterAll {
    Remove-Variable RomSave, RomContent, RomOrder, RomAtRemove, RomProgress, RomZip -Scope Global -ErrorAction SilentlyContinue
    Remove-DlTestRoot $script:TestRoot
}

Describe 'The telegram job' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        $global:RomOrder = @()
        Mock -ModuleName DlScripts Remove-QBittorrentTorrent { $global:RomAtRemove = (Test-Path -LiteralPath $global:RomContent) }
        Mock -ModuleName DlScripts Wait-RomTorrent {
            [pscustomobject]@{ state = 'uploading'; progress = 1.0; content_path = $global:RomContent; save_path = $global:RomSave; name = 'Game' }
        }
    }

    It 'owned torrent: releases it from qBittorrent while the data is still in staging, then moves it' {
        $job = New-TgJob
        Invoke-RomWorkerNow $job
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 1 -ParameterFilter { $Hash -eq 'abc' }
        $global:RomAtRemove | Should -BeTrue
        $dest = Join-Path (Join-Path (Split-Path (Split-Path $global:RomSave)) 'switch') 'Game Title'
        (Join-Path $dest 'Game.nsp') | Should -Exist
        $global:RomContent | Should -Not -Exist
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.message | Should -Be "Installed: $dest"
        @($back.state.installed) | Should -Be @($dest)
        Should -Invoke -ModuleName DlScripts Wait-RomTorrent -Times 1 -ParameterFilter { $OwnsTorrent }
    }

    It 'already-present torrent: copies, never removes it, leaves the files and the entry alone' {
        $job = New-TgJob -Owned $false
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 0
        Should -Invoke -ModuleName DlScripts Wait-RomTorrent -Times 1 -ParameterFilter { -not $OwnsTorrent }
        (Join-Path $global:RomContent 'Game.nsp') | Should -Exist
        (Join-Path (Join-Path (Join-Path (Split-Path (Split-Path $global:RomSave)) 'switch') 'Game Title') 'Game.nsp') | Should -Exist
    }

    It 'a migrated dlrom job keeps its old .dlrom-torrent location and files from it' {
        $job = New-TgJob -Staging '.dlrom-torrent'
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        $global:RomContent | Should -Not -Exist
        (Join-Path (Join-Path (Split-Path (Split-Path $global:RomSave)) 'switch') 'Game Title\Game.nsp') | Should -Exist
        (Split-Path -Leaf (Split-Path $global:RomSave -Parent)) | Should -Be '.dlrom-torrent'
    }

    It 'syncs Steam once for a rule that has a parser' {
        $job = New-TgJob
        Invoke-RomWorkerNow $job
        Should -Invoke -ModuleName DlScripts Sync-RomToSteam -Times 1 -ParameterFilter { $RomDest -eq $job.destination -and $InstalledCount -eq 1 }
    }

    It 'skips Steam for --no-steam, for a manual console and when steamSync is off' {
        Invoke-RomWorkerNow (New-TgJob -NoSteam $true)
        Invoke-RomWorkerNow (New-TgJob -Folder 'psvita' -Files @('app\PCSE00001\eboot.bin'))
        New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $env:DL_CONFIG_HOME 'config.json') -Value '{ "rom": { "steamSync": false } }'
        InModuleScope DlScripts { Clear-DlConfigCache }
        Invoke-RomWorkerNow (New-TgJob)
        Should -Invoke -ModuleName DlScripts Sync-RomToSteam -Times 0
        Remove-Item -LiteralPath (Join-Path $env:DL_CONFIG_HOME 'config.json') -Force
    }

    It 'still completes when the Steam sync throws' {
        Mock -ModuleName DlScripts Sync-RomToSteam { throw 'srm exploded' }
        $job = New-TgJob
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
    }

    It 'records the manual note on the job and in the completion message' {
        $job = New-TgJob -Folder 'psvita' -Files @('app\PCSE00001\eboot.bin')
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.state.manualNote | Should -Match 'Vita3K'
        $back.message | Should -BeLike 'Installed - manual step: *Vita3K*'
    }

    It 'puts the real failure reason in the job message and leaves the data in staging' {
        $job = New-TgJob -Files @('readme.txt')
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Match '\.nsp'
        (Join-Path $global:RomContent 'readme.txt') | Should -Exist
        Should -Invoke -ModuleName DlScripts Sync-RomToSteam -Times 0
    }

    It 'a stalled wait fails the job with the stall reason and keeps the torrent, so dl resume waits again' {
        Mock -ModuleName DlScripts Wait-RomTorrent { throw 'stalled: no progress for 60m' }
        $job = New-TgJob
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Be 'stalled: no progress for 60m'
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 0
        Invoke-RomWorkerNow $job
        Should -Invoke -ModuleName DlScripts Wait-RomTorrent -Times 2
    }

    It 'fails clearly, without waiting, when qBittorrent is not running' {
        Mock -ModuleName DlScripts Test-QBittorrentRunning { $false }
        $job = New-TgJob
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Match 'qBittorrent is not reachable'
        $back.message | Should -Match "dl resume $($job.id)"
        Should -Invoke -ModuleName DlScripts Wait-RomTorrent -Times 0
    }

    It 'refuses to file a whole download folder when the torrent has no folder of its own' {
        Mock -ModuleName DlScripts Wait-RomTorrent { [pscustomobject]@{ state = 'uploading'; progress = 1.0; content_path = $global:RomSave; save_path = $global:RomSave } }
        $job = New-TgJob
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).message | Should -Match 'no folder of its own'
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 0
    }

    It 'after a failed install a resume files from the recorded content without waiting for the torrent again' {
        $job = New-TgJob -Files @('readme.txt')
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.state.contentPath | Should -Be $global:RomContent
        $null = New-TFile (Join-Path $global:RomContent 'Game.nsp')
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        Should -Invoke -ModuleName DlScripts Wait-RomTorrent -Times 1
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 1
        (Join-Path (Join-Path (Join-Path (Split-Path (Split-Path $global:RomSave)) 'switch') 'Game Title') 'Game.nsp') | Should -Exist
    }

    It 'keeps a file of 1 MB or more that was not filed and names it in the job message' {
        $job = New-TgJob -Folder 'n3ds' -Files @('Game.3ds')
        [System.IO.File]::WriteAllBytes((Join-Path $global:RomContent 'extras.pkg'), (New-Object byte[] 1MB))
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.message | Should -Match 'extras.pkg'
        (Join-Path $global:RomContent 'extras.pkg') | Should -Exist
    }

    It 'files both discs of a two-disc game' {
        $job = New-TgJob -Folder 'gc' -Files @('Game (Disc 1).iso', 'Game (Disc 2).iso')
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $job.destination -Recurse -File | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Game (Disc 1).iso', 'Game (Disc 2).iso')
    }

    It 'files an unpacked Xbox 360 game with every file it came with' {
        $job = New-TgJob -Folder 'xbox360' -Files @('default.xex', 'media\intro.bik', 'data\level1.pak')
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        $dir = Join-Path $job.destination 'Game Title'
        foreach ($file in 'default.xex', 'media\intro.bik', 'data\level1.pak') { Join-Path $dir $file | Should -Exist }
    }

    It 'hands the worker a progress callback and completes' {
        Mock -ModuleName DlScripts Wait-RomTorrent {
            & $OnProgress 500 1000 'Game'
            [pscustomobject]@{ state = 'uploading'; progress = 1.0; content_path = $global:RomContent; save_path = $global:RomSave; name = 'Game' }
        }
        $job = New-TgJob
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        Should -Invoke -ModuleName DlScripts Wait-RomTorrent -Times 1 -ParameterFilter { $null -ne $OnProgress }
    }
}

Describe 'The web job' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Save-DlHttpFile {
            [System.IO.File]::WriteAllBytes($Path, [byte[]](1..20))
            if ($OnProgress) { & $OnProgress 20 20 }
            [pscustomobject]@{ Path = $Path }
        }
    }


    It 'downloads, files the ROM, adds it to Steam and records the PS2 handoff' {
        Mock -ModuleName DlScripts Get-Ps2Handoff { '[HANDOFF] platform=ps2 serial=SLUS-1 title="Game"' }
        $job = New-WebJob
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        (Join-Path $job.destination 'Game (USA).iso') | Should -Exist
        $back.state.items[0].status | Should -Be 'done'
        $back.state.handoff | Should -Match 'serial=SLUS-1'
        Should -Invoke -ModuleName DlScripts Sync-RomToSteam -Times 1
    }

    It 'resumes: a link that is done is not downloaded again' {
        $job = New-WebJob -Labels @('Disc 1.iso', 'Disc 2.iso')
        Mock -ModuleName DlScripts Save-DlHttpFile {
            if ($Uri -match 'Disc%202|Disc 2') { throw 'connection lost' }
            [System.IO.File]::WriteAllBytes($Path, [byte[]](1..20))
            [pscustomobject]@{ Path = $Path }
        }
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Match '1 of 2 download\(s\) failed: Disc 2.iso'
        $back.state.items[0].status | Should -Be 'done'
        Mock -ModuleName DlScripts Save-DlHttpFile {
            [System.IO.File]::WriteAllBytes($Path, [byte[]](1..20))
            [pscustomobject]@{ Path = $Path }
        }
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        Should -Invoke -ModuleName DlScripts Save-DlHttpFile -Times 1 -ParameterFilter { $Uri -match 'Disc 1' }
        (Join-Path $job.destination 'Disc 2.iso') | Should -Exist
    }

    It 'keeps the download when it cannot be installed, and a resume files it' {
        $path = Join-Path $script:TestRoot 'good.zip'
        New-DlTestZip -Path $path -Entries @{ 'Game (USA).iso' = 'iso' }
        $global:RomZip = [System.IO.File]::ReadAllBytes($path)
        Mock -ModuleName DlScripts Save-DlHttpFile { [System.IO.File]::WriteAllBytes($Path, [byte[]](@(0x50, 0x4B, 3, 4) + @(9) * 40)); [pscustomobject]@{ Path = $Path } }
        $job = New-WebJob -Labels @('Game.zip')
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Match 'The download is kept'
        $kept = Join-Path (Join-Path (Join-Path (Split-Path $job.destination) '.dl-rom-torrent') $job.id) 'Game.zip'
        $kept | Should -Exist
        Mock -ModuleName DlScripts Save-DlHttpFile { [System.IO.File]::WriteAllBytes($Path, $global:RomZip); [pscustomobject]@{ Path = $Path } }
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        @($back.state.items[0].path) | Should -Be @((Join-Path $job.destination 'Game (USA).iso'))
        $kept | Should -Not -Exist
    }

    It 'keeps a Vita3K archive zipped and says why' {
        $job = New-WebJob -Labels @('Game [vita3k].zip') -Build 'emu' -NoExtract $true
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.message | Should -Match 'Vita3K build, left zipped'
        Test-Path -LiteralPath (Join-Path $job.destination 'Game [vita3k].zip') | Should -BeTrue
    }
}

Describe 'The PS2 archive job' {

    BeforeEach {
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        $global:RomSave = Join-Path $script:TestRoot ('ps2save-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $null = New-TFile (Join-Path $global:RomSave 'Archive/Sony - PlayStation 2/Game (USA).iso') -Size 30
        Mock -ModuleName DlScripts Get-QBittorrentFile { @([pscustomobject]@{ name = 'Archive/other.zip'; priority = 0 }, [pscustomobject]@{ name = 'Archive/Sony - PlayStation 2/Game (USA).iso'; priority = 0 }) }
        Mock -ModuleName DlScripts Set-QBittorrentSingleFile { }
        Mock -ModuleName DlScripts Start-QBittorrentTorrent { }
        Mock -ModuleName DlScripts Remove-QBittorrentTorrent { }
        Mock -ModuleName DlScripts Invoke-QBittorrentApi { }
        Mock -ModuleName DlScripts Get-Ps2Handoff { '[HANDOFF] x' }
        Mock -ModuleName DlScripts Wait-RomTorrent { [pscustomobject]@{ save_path = $global:RomSave; state = 'stalledUP' } }
    }


    It 'adds the torrent stopped, selects the one file by name, starts it, files the game and removes the entry it added' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @() }
        Mock -ModuleName DlScripts Add-RomTorrent { @{ Hash = 'h1'; AlreadyPresent = $false } }
        $job = New-Ps2Job
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.state.owned | Should -BeTrue
        (Join-Path $job.destination 'Game (USA).iso') | Should -Exist
        $back.state.handoff | Should -Be '[HANDOFF] x'
        Should -Invoke -ModuleName DlScripts Add-RomTorrent -Times 1 -ParameterFilter { $Stopped }
        Should -Invoke -ModuleName DlScripts Set-QBittorrentSingleFile -Times 1 -ParameterFilter { $TargetIndex -eq 1 -and $FileCount -eq 2 }
        Should -Invoke -ModuleName DlScripts Start-QBittorrentTorrent -Times 1
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 1
    }

    It 'a torrent the user already had: asks for the one file only, copies it, never starts or removes the torrent' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @([pscustomobject]@{ hash = 'h1' }) }
        Mock -ModuleName DlScripts Add-RomTorrent { throw 'must not add' }
        $job = New-Ps2Job
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        (Join-Path $global:RomSave 'Archive/Sony - PlayStation 2/Game (USA).iso') | Should -Exist
        (Join-Path $job.destination 'Game (USA).iso') | Should -Exist
        Should -Invoke -ModuleName DlScripts Invoke-QBittorrentApi -Times 1 -ParameterFilter { $Path -match 'filePrio' -and $Form.id -eq '1' }
        Should -Invoke -ModuleName DlScripts Set-QBittorrentSingleFile -Times 0
        Should -Invoke -ModuleName DlScripts Start-QBittorrentTorrent -Times 0
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 0
    }

    It 'a resumed job that added the torrent still owns it' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @([pscustomobject]@{ hash = 'h1' }) }
        Mock -ModuleName DlScripts Add-RomTorrent { throw 'must not add' }
        $job = New-Ps2Job -Owned $true
        Invoke-RomWorkerNow $job
        Should -Invoke -ModuleName DlScripts Remove-QBittorrentTorrent -Times 1
        Should -Invoke -ModuleName DlScripts Wait-RomTorrent -Times 1 -ParameterFilter { $OwnsTorrent -and $FileIndex -eq 1 }
    }

    It 'removes only the own top folder of the torrent, not the save path every torrent shares' {
        Mock -ModuleName DlScripts Get-QBittorrentTorrent { @() }
        Mock -ModuleName DlScripts Add-RomTorrent { @{ Hash = 'h1'; AlreadyPresent = $false } }
        $null = New-TFile (Join-Path $global:RomSave 'Other/keep.txt')
        Invoke-RomWorkerNow (New-Ps2Job)
        (Join-Path $global:RomSave 'Other/keep.txt') | Should -Exist
        (Join-Path $global:RomSave 'Archive') | Should -Not -Exist
    }
}
