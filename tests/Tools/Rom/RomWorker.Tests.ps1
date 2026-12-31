# Tests for Tools/Rom/RomWorker.ps1 and RomWorkerTorrent.ps1 - the rom job worker, end to end through the job
# store. Everything inside the module runs; qBittorrent and the web downloads are the fake HTTP handler, the
# clock is fake, and srm-wrapper is a script in the test root. No native tool or Steam ROM Manager runs.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    $script:TestRoot = New-DlTestRoot
    $script:SrmLog = Join-Path $script:TestRoot 'srm.log'
    # Without 7-Zip on PATH or in a known folder, zips go through the built-in reader.
    $script:OldPath = $env:PATH
    $env:PATH = Join-Path $env:SystemRoot 'System32'
    Mock -ModuleName DlScripts Get-DlKnownToolDirectory { @() }
    Mock -ModuleName DlScripts Invoke-DlNativeTool { throw 'no native tool may start' }
    Mock -ModuleName DlScripts Start-DlDetachedProcess { throw 'no process may start' }
    Mock -ModuleName DlScripts Start-Process { throw 'no process may start' }
    Mock -ModuleName DlScripts Get-Process { } -ParameterFilter { $Name -eq 'steam' }
    Mock -ModuleName DlScripts Get-DlUtcNow { $global:RomClock }
    Mock -ModuleName DlScripts Wait-DlDelay { $global:RomClock = $global:RomClock.AddSeconds($Seconds) }

    function New-TFile {
        param([string]$Path, [int]$Size = 10)
        $dir = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [System.IO.File]::WriteAllBytes($Path, [byte[]](1..$Size | ForEach-Object { 65 }))
        return $Path
    }

    function Set-WorkerConfig {
        param([bool]$SteamSync = $true, [int]$WrapperExit = 0)
        $wrapper = Join-Path $script:TestRoot 'srm-wrapper.ps1'
        Set-Content -LiteralPath $wrapper -Value "Add-Content -LiteralPath '$($script:SrmLog)' -Value (`$args -join '|'); exit $WrapperExit"
        $srm = Join-Path $script:TestRoot 'srm.exe'
        Set-Content -LiteralPath $srm -Value ''
        $index = Join-Path $script:TestRoot 'GameIndex.yaml'
        Set-Content -LiteralPath $index -Value "SLUS-00001:`n  name: `"Game`"`n  region: `"NTSC-U`""
        Set-DlTestConfig @{
            qbittorrent = @{ url = 'http://qbit' }
            destinations = @{ rom = (Join-Path $script:TestRoot 'roms') }
            rom = @{ steamSync = $SteamSync; srmWrapperCmd = $wrapper; srmExe = $srm; ps2GameIndexPath = $index; telegramStallTimeoutSec = 60 }
        }
        InModuleScope DlScripts { Get-RomRoot } | Should -BeLike "$($script:TestRoot)*"
    }

    # The --rom-dir of every sync the fake srm-wrapper was asked for.
    function Get-Synced {
        if (Test-Path -LiteralPath $script:SrmLog) { @(Get-Content -LiteralPath $script:SrmLog) | ForEach-Object { ($_ -split '\|')[1] } }
    }

    function New-Torrent {
        param([string]$Content = $script:Content, [string]$SavePath = $script:Save, [double]$Progress = 1.0, [string]$State = 'uploading')
        @{ hash = 'abc'; name = 'Game'; state = $State; progress = $Progress; size = 1000; content_path = $Content; save_path = $SavePath }
    }

    # A telegram job whose torrent has already finished in staging.
    function New-TgJob {
        param([string]$Folder = 'switch', [string]$Title = 'Game Title', [bool]$Owned = $true, [bool]$NoSteam = $false, [string[]]$Files = @('Game.nsp'), [string]$Staging = '.dl-rom-torrent')
        $script:Case = Join-Path $script:TestRoot ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $script:Save = Join-Path (Join-Path $script:Case $Staging) $Folder
        $script:Content = Join-Path $script:Save 'Game Name'
        foreach ($file in $Files) { $null = New-TFile (Join-Path $script:Content $file) }
        InModuleScope DlScripts -Parameters @{ Case = $script:Case; Folder = $Folder; Title = $Title; Owned = $Owned; NoSteam = $NoSteam; Save = $script:Save } {
            param($Case, $Folder, $Title, $Owned, $NoSteam, $Save)
            $state = @{ kind = 'telegram'; query = 'q'; platform = $Folder; region = ''; build = ''; noExtract = $false; noSteam = $NoSteam
                bot = 'b'; sizeText = ''; command = '/download1'; torrentFile = ''; savePath = $Save; hash = 'abc'; owned = $Owned
                installed = @(); manualNote = ''; handoff = ''; step = 'downloading' }
            New-DlJob -Tool 'rom' -Title $Title -Destination (Join-Path $Case $Folder) -Unit bytes -State $state
        }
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

    # A PS2 archive job with a real .torrent; $script:Save holds the downloaded file.
    function New-Ps2Job {
        param([bool]$Owned = $false)
        $dest = Join-Path $script:TestRoot ('ps2dest-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        InModuleScope DlScripts -Parameters @{ Dest = $dest; Save = $script:Save; Owned = $Owned; Hash = $script:Ps2Hash; Torrent = $script:Ps2Torrent } {
            param($Dest, $Save, $Owned, $Hash, $Torrent)
            $state = @{ kind = 'torrent'; query = 'q'; platform = 'ps2'; region = ''; build = ''; noExtract = $false; noSteam = $true
                torrentFile = $Torrent; hash = $Hash; fileIndex = 7; filePath = 'Archive/Sony - PlayStation 2/Game (USA).iso'
                savePath = $Save; owned = $Owned; installed = @(); manualNote = ''; handoff = ''; step = 'downloading' }
            New-DlJob -Tool 'rom' -Title 'Game' -Destination (Join-Path $Dest 'ps2') -Unit bytes -Total 30 -State $state
        }
    }

    function Get-RomJobNow { param($Job) InModuleScope DlScripts -Parameters @{ Id = $Job.id } { param($Id) Get-DlJobRecord -Id $Id } }
    function Invoke-RomWorkerNow { param($Job) InModuleScope DlScripts -Parameters @{ Id = $Job.id } { param($Id) [void](Invoke-DlJobWorker -Id $Id) } }
    function Get-Change { Get-DlFakeQBittorrentChange -Handler $script:Fake }
}

AfterAll {
    $env:PATH = $script:OldPath
    Remove-Variable RomClock -Scope Global -ErrorAction SilentlyContinue
    Remove-DlTestRoot $script:TestRoot
}

Describe 'The telegram job' {

    BeforeEach {
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        $global:RomClock = [datetime]'2026-01-01'
        Set-WorkerConfig
        Remove-Item -LiteralPath $script:SrmLog -ErrorAction SilentlyContinue
        $script:Fake = Use-DlFakeHttp
    }
    AfterEach { InModuleScope DlScripts { Set-DlLogOption -FilePath '' } }

    It 'owned torrent: releases it from qBittorrent and moves the data out of staging' {
        $job = New-TgJob
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        Get-Change | Should -Be 'delete hashes=abc&deleteFiles=false'
        $dest = Join-Path (Join-Path $script:Case 'switch') 'Game Title'
        (Join-Path $dest 'Game.nsp') | Should -Exist
        $script:Content | Should -Not -Exist
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.message | Should -Be "Installed: $dest"
        @($back.state.installed) | Should -Be @($dest)
    }

    It 'already-present torrent: copies, never removes it, leaves the files and the entry alone' {
        $job = New-TgJob -Owned $false
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        Get-Change | Should -BeNullOrEmpty
        (Join-Path $script:Content 'Game.nsp') | Should -Exist
        (Join-Path $script:Case 'switch\Game Title\Game.nsp') | Should -Exist
    }

    It 'a migrated dlrom job keeps its old .dlrom-torrent location and files from it' {
        $job = New-TgJob -Staging '.dlrom-torrent'
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        $script:Content | Should -Not -Exist
        (Join-Path $script:Case 'switch\Game Title\Game.nsp') | Should -Exist
    }

    It 'syncs Steam once for a rule that has a parser' {
        $job = New-TgJob
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        @(Get-Synced) | Should -Be @($job.destination)
    }

    It 'skips Steam for --no-steam, for a manual console and when steamSync is off' {
        $first = New-TgJob -NoSteam $true
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $first
        $second = New-TgJob -Folder 'psvita' -Files @('app\PCSE00001\eboot.bin')
        $script:Fake = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $second
        Set-WorkerConfig -SteamSync $false
        $third = New-TgJob
        $script:Fake = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $third
        foreach ($job in $first, $second, $third) { (Get-RomJobNow $job).status | Should -Be 'completed' }
        Get-Synced | Should -BeNullOrEmpty
    }

    It 'still completes when the Steam sync fails' {
        Set-WorkerConfig -WrapperExit 1
        $job = New-TgJob
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
    }

    It 'records the manual note on the job and in the completion message' {
        $job = New-TgJob -Folder 'psvita' -Files @('app\PCSE00001\eboot.bin')
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.state.manualNote | Should -Match 'Vita3K'
        $back.message | Should -BeLike 'Installed - manual step: *Vita3K*'
    }

    It 'puts the real failure reason in the job message and leaves the data in staging' {
        $job = New-TgJob -Files @('readme.txt')
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Match '\.nsp'
        (Join-Path $script:Content 'readme.txt') | Should -Exist
        Get-Synced | Should -BeNullOrEmpty
    }

    It 'a stalled torrent fails the job with the stall reason and keeps it, so dl resume waits again' {
        $job = New-TgJob
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent -Progress 0.5 -State 'stalledDL')
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Be 'stalled: no progress for 1m'
        $asked = $script:Fake.GetRequests().Count
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).message | Should -Be 'stalled: no progress for 1m'
        $script:Fake.GetRequests().Count | Should -BeGreaterThan $asked
        Get-Change | Should -BeNullOrEmpty
    }

    It 'fails clearly, without waiting, when qBittorrent is not running' {
        $job = New-TgJob
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Match 'qBittorrent is not reachable at http://qbit'
        $back.message | Should -Match "dl resume $($job.id)"
        @($script:Fake.GetRequests() | Where-Object { ([string]$_.Uri) -match 'torrents/info' }).Count | Should -Be 0
    }

    It 'refuses to file a whole download folder when the torrent has no folder of its own' {
        $job = New-TgJob
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent -Content $script:Save)
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).message | Should -Match 'no folder of its own'
        Get-Change | Should -BeNullOrEmpty
        (Join-Path $script:Content 'Game.nsp') | Should -Exist
    }

    It 'after a failed install a resume files from the recorded content without waiting for the torrent again' {
        $job = New-TgJob -Files @('readme.txt')
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.state.contentPath | Should -Be $script:Content
        Get-Change | Should -Be 'delete hashes=abc&deleteFiles=false'
        $null = New-TFile (Join-Path $script:Content 'Game.nsp')
        # qBittorrent no longer lists the torrent, so a second wait would fail the job.
        $script:Fake = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Fake
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        Get-Change | Should -BeNullOrEmpty
        (Join-Path $script:Case 'switch\Game Title\Game.nsp') | Should -Exist
    }

    It 'keeps a file of 1 MB or more that was not filed and names it in the job message' {
        $job = New-TgJob -Folder 'n3ds' -Files @('Game.3ds')
        [System.IO.File]::WriteAllBytes((Join-Path $script:Content 'extras.pkg'), (New-Object byte[] 1MB))
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.message | Should -Match 'extras.pkg'
        (Join-Path $script:Content 'extras.pkg') | Should -Exist
    }

    It 'files both discs of a two-disc game' {
        $job = New-TgJob -Folder 'gc' -Files @('Game (Disc 1).iso', 'Game (Disc 2).iso')
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        @(Get-ChildItem -LiteralPath $job.destination -Recurse -File | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Game (Disc 1).iso', 'Game (Disc 2).iso')
    }

    It 'files an unpacked Xbox 360 game with every file it came with' {
        $job = New-TgJob -Folder 'xbox360' -Files @('default.xex', 'media\intro.bik', 'data\level1.pak')
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        $dir = Join-Path $job.destination 'Game Title'
        foreach ($file in 'default.xex', 'media\intro.bik', 'data\level1.pak') { Join-Path $dir $file | Should -Exist }
    }

    It 'records the download progress on the job while it waits' {
        $job = New-TgJob
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent -Progress 0.5 -State 'downloading')
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent (New-Torrent)
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.progress.total | Should -Be 1000
    }
}

Describe 'The web job' {

    BeforeEach {
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        $global:RomClock = [datetime]'2026-01-01'
        Set-WorkerConfig
        Remove-Item -LiteralPath $script:SrmLog -ErrorAction SilentlyContinue
        $script:Fake = Use-DlFakeHttp
        function Add-Download { param([string]$Pattern, [byte[]]$Bytes = (1..20)) $script:Fake.AddRoute("^GET https://dl\.example/$Pattern", (New-DlFakeResponse -Bytes $Bytes)) }
    }
    AfterEach { InModuleScope DlScripts { Set-DlLogOption -FilePath '' } }

    It 'downloads, files the ROM, adds it to Steam and records the PS2 handoff' {
        Add-Download 'Game'
        $job = New-WebJob
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        (Join-Path $job.destination 'Game (USA).iso') | Should -Exist
        $back.state.items[0].status | Should -Be 'done'
        $back.state.handoff | Should -Match 'serial=SLUS-00001'
        @(Get-Synced) | Should -Be @($job.destination)
    }

    It 'resumes: a link that is done is not downloaded again' {
        $job = New-WebJob -Labels @('Disc 1.iso', 'Disc 2.iso')
        Add-Download 'Disc%201'
        $script:Fake.AddRoute('^GET https://dl\.example/Disc%202', (New-DlFakeResponse -Status 404))
        Add-Download 'Disc%202'
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Match '1 of 2 download\(s\) failed: Disc 2.iso'
        $back.state.items[0].status | Should -Be 'done'
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        @($script:Fake.GetRequests() | Where-Object { ([string]$_.Uri) -match 'Disc 1' }).Count | Should -Be 1
        (Join-Path $job.destination 'Disc 2.iso') | Should -Exist
    }

    It 'keeps the download when it cannot be installed, and a resume files it' {
        $path = Join-Path $script:TestRoot 'good.zip'
        New-DlTestZip -Path $path -Entries @{ 'Game (USA).iso' = 'iso' }
        Add-Download 'Game' -Bytes ([byte[]](@(0x50, 0x4B, 3, 4) + @(9) * 40))
        Add-Download 'Game' -Bytes ([System.IO.File]::ReadAllBytes($path))
        $job = New-WebJob -Labels @('Game.zip')
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'failed'
        $back.message | Should -Match 'The download is kept'
        $kept = Join-Path (Join-Path (Join-Path (Split-Path $job.destination) '.dl-rom-torrent') $job.id) 'Game.zip'
        $kept | Should -Exist
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        @($back.state.items[0].path) | Should -Be @((Join-Path $job.destination 'Game (USA).iso'))
        $kept | Should -Not -Exist
    }

    It 'keeps a Vita3K archive zipped and says why' {
        Add-Download 'Game'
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
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        $global:RomClock = [datetime]'2026-01-01'
        Set-WorkerConfig
        $script:Fake = Use-DlFakeHttp
        $script:Save = Join-Path $script:TestRoot ('ps2save-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $null = New-TFile (Join-Path $script:Save 'Archive/Sony - PlayStation 2/Game (USA).iso') -Size 30
        $script:Ps2Torrent = Join-Path $script:TestRoot 'a.torrent'
        $bytes = InModuleScope DlScripts { ConvertTo-DlBencode -Value @{ info = @{ name = 'Archive'; length = 30 } } }
        [System.IO.File]::WriteAllBytes($script:Ps2Torrent, [byte[]]$bytes)
        $script:Ps2Hash = InModuleScope DlScripts -Parameters @{ Path = $script:Ps2Torrent } { param($Path) Get-DlTorrentInfoHash -Bytes ([System.IO.File]::ReadAllBytes($Path)) }
        $script:Listed = @{ hash = $script:Ps2Hash; name = 'Archive'; state = 'stalledUP'; progress = 1.0; size = 60; save_path = $script:Save }
        $script:Files = @{ $script:Ps2Hash = @(
                @{ name = 'Archive/other.zip'; priority = 0; progress = 0.0; size = 30 },
                @{ name = 'Archive/Sony - PlayStation 2/Game (USA).iso'; priority = 0; progress = 1.0; size = 30 }) }
        # Not in qBittorrent when the job and then Add-RomTorrent look; listed once it was added.
        function Add-NewTorrent {
            Add-DlFakeQBittorrent -Handler $script:Fake
            Add-DlFakeQBittorrent -Handler $script:Fake
            Add-DlFakeQBittorrent -Handler $script:Fake -Torrent $script:Listed -File $script:Files
        }
    }
    AfterEach { InModuleScope DlScripts { Set-DlLogOption -FilePath '' } }

    It 'adds the torrent stopped, selects the one file by name, starts it, files the game and removes the entry it added' {
        Add-NewTorrent
        $job = New-Ps2Job
        Invoke-RomWorkerNow $job
        $back = Get-RomJobNow $job
        $back.status | Should -Be 'completed'
        $back.state.owned | Should -BeTrue
        (Join-Path $job.destination 'Game (USA).iso') | Should -Exist
        $back.state.handoff | Should -Match 'serial=SLUS-00001'
        $change = @(Get-Change)
        $change.Count | Should -Be 5
        $change[0] | Should -Match '^add [\s\S]*name="?stopped"?\s+true'
        $change[1] | Should -Match '^filePrio .*id=0%7C1.*'
        $change[1] | Should -Match 'priority=0'
        $change[2] | Should -Match '^filePrio '
        $change[2] | Should -Match 'id=1(&|$)'
        $change[2] | Should -Match 'priority=1'
        $change[3] | Should -Be "start hashes=$($script:Ps2Hash)"
        $change[4] | Should -Be "delete hashes=$($script:Ps2Hash)&deleteFiles=false"
    }

    It 'a torrent the user already had: asks for the one file only, copies it, never starts or removes the torrent' {
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent $script:Listed -File $script:Files
        $job = New-Ps2Job
        Invoke-RomWorkerNow $job
        (Get-RomJobNow $job).status | Should -Be 'completed'
        (Join-Path $script:Save 'Archive/Sony - PlayStation 2/Game (USA).iso') | Should -Exist
        (Join-Path $job.destination 'Game (USA).iso') | Should -Exist
        $change = @(Get-Change)
        $change.Count | Should -Be 1
        $change[0] | Should -Match '^filePrio '
        $change[0] | Should -Match 'id=1(&|$)'
        $change[0] | Should -Match 'priority=1'
    }

    It 'a resumed job that added the torrent still owns it' {
        Add-DlFakeQBittorrent -Handler $script:Fake -Torrent $script:Listed -File $script:Files
        $job = New-Ps2Job -Owned $true
        Invoke-RomWorkerNow $job
        @(Get-Change)[-1] | Should -Be "delete hashes=$($script:Ps2Hash)&deleteFiles=false"
        (Join-Path $script:Save 'Archive/Sony - PlayStation 2/Game (USA).iso') | Should -Not -Exist
    }

    It 'removes only the own top folder of the torrent, not the save path every torrent shares' {
        Add-NewTorrent
        $null = New-TFile (Join-Path $script:Save 'Other/keep.txt')
        Invoke-RomWorkerNow (New-Ps2Job)
        (Join-Path $script:Save 'Other/keep.txt') | Should -Exist
        (Join-Path $script:Save 'Archive') | Should -Not -Exist
    }
}
