# dl link end to end: the link is read, saved and handed to qBittorrent by the real code over the fake HTTP handler,
# and no worker process starts.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Link {
        param([string]$Url, [string]$Dest)
        InModuleScope DlScripts -Parameters @{ Url = $Url; Dest = $Dest } { Invoke-DlLink -Url $Url -Dest $Dest }
    }
    function script:Invoke-Worker {
        param([string]$Id)
        InModuleScope DlScripts -Parameters @{ Id = $Id } {
            $job = Get-DlJobRecord -Id $Id
            @{ Job = $job; Outcome = (Invoke-DlLinkJob -Job $job) }
        }
    }
    # Every link serves this file; qBittorrent is at http://qbit.
    function script:Set-Remote {
        param([string]$Name = 'tool.zip', [int]$Length = 10, [string]$ContentType = 'application/zip', [bool]$Attachment = $false)
        $script:Http = Use-DlFakeHttp
        Add-DlFakeQBittorrent -Handler $script:Http
        $disposition = if ($Name) { "$(if ($Attachment) { 'attachment' } else { 'inline' }); filename=`"$Name`"" } else { '' }
        $bytes = New-Object byte[] $Length
        $script:Http.AddRoute('^GET http://x/', (New-DlFakeResponse -Bytes $bytes -ContentType $ContentType -ContentDisposition $disposition))
    }
    function script:Get-Added { @(Get-DlFakeQBittorrentChange -Handler $script:Http | Where-Object { $_ -like 'add *' } | ForEach-Object { [uri]::UnescapeDataString($_) }) }
    function script:Get-LinkJobs { InModuleScope DlScripts { @(Get-DlJobList) } }
}

Describe 'dl link' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Folder = Join-Path $script:Root 'Downloads'
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://qbit' }; destinations = @{ download = $script:Folder } }
        InModuleScope DlScripts { Resolve-DlDestination -Media download } | Should -BeLike "$($script:Root)*"
        Mock -ModuleName DlScripts Start-DlDetachedProcess { 4242 }
        Set-Remote
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'starts a job, reserves the .part and reports the job' {
        $result = Invoke-Link 'http://x/tool.zip' $script:Folder
        $path = Join-Path $script:Folder 'tool.zip'
        $result.status | Should -Be 'started'
        $result.path | Should -Be $path
        $result.bytes | Should -Be 10
        Test-Path -LiteralPath "$path.part" | Should -BeTrue
        Test-Path -LiteralPath $path | Should -BeFalse
        $job = InModuleScope DlScripts -Parameters @{ Id = $result.jobId } { Get-DlJobRecord -Id $Id }
        $job.tool | Should -Be 'link'
        $job.destination | Should -Be $script:Folder
        $job.progress.total | Should -Be 10
        $job.state.url | Should -Be 'http://x/tool.zip'
        $job.state.path | Should -Be $path
        $job.state.sizeBytes | Should -Be 10
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
    }

    It 'gives no size when the server does not tell it' {
        Set-Remote -Length 0
        $result = Invoke-Link 'http://x/tool.zip' $script:Folder
        $result.status | Should -Be 'started'
        $result.PSObject.Properties.Name | Should -Not -Contain 'size'
        $result.PSObject.Properties.Name | Should -Not -Contain 'bytes'
    }

    It 'refuses a web page without a job or a file' {
        Set-Remote -Name 'index.html' -ContentType 'text/html'
        { Invoke-Link 'http://x/index.html' $script:Folder } | Should -Throw '*web page, not a file*'
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 0 -Exactly
        Test-Path -LiteralPath $script:Folder | Should -BeFalse
    }

    It 'takes an html attachment as a file' {
        Set-Remote -Name 'page.html' -ContentType 'text/html' -Attachment $true
        (Invoke-Link 'http://x/dl?id=1' $script:Folder).status | Should -Be 'started'
    }

    It 'rejects something that is not a link as a usage error' {
        $failure = try { Invoke-Link 'ftp://x/a' $script:Folder } catch { $_.Exception }
        InModuleScope DlScripts -Parameters @{ Failure = $failure } { Test-DlUsageError -Exception $Failure } | Should -BeTrue
    }

    It 'passes a magnet on exactly as given, titled by its dn' {
        $magnet = 'magnet:?xt=urn:btih:ABC&dn=My+Linux%20ISO&tr=http%3A%2F%2Ft%2Fannounce'
        $result = Invoke-Link $magnet $script:Folder
        $result.status | Should -Be 'queued'
        $result.title | Should -Be 'My Linux ISO'
        $added = @(Get-Added)
        $added.Count | Should -Be 1
        $added[0].Contains($magnet) | Should -BeTrue
        $added[0].Contains($script:Folder) | Should -BeTrue
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 0 -Exactly
    }

    It 'sends a .torrent file to qBittorrent' {
        Set-Remote -Name 'ubuntu.torrent' -ContentType 'application/x-bittorrent'
        (Invoke-Link 'http://x/ubuntu.torrent' $script:Folder).status | Should -Be 'queued'
        $added = @(Get-Added)
        $added.Count | Should -Be 1
        $added[0].Contains('http://x/ubuntu.torrent') | Should -BeTrue
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 0 -Exactly
    }

    It 'names the file download when the link gives no name' {
        Set-Remote -Name ''
        (Invoke-Link 'http://x/' $script:Folder).path | Should -Be (Join-Path $script:Folder 'download')
    }

    It 'never overwrites a different file: the same name becomes " (2)"' {
        New-Item -ItemType Directory -Path $script:Folder | Out-Null
        $first = Join-Path $script:Folder 'tool.zip'
        [System.IO.File]::WriteAllBytes($first, [byte[]](1, 2, 3))
        $result = Invoke-Link 'http://x/tool.zip' $script:Folder
        $result.status | Should -Be 'started'
        $result.path | Should -Be (Join-Path $script:Folder 'tool (2).zip')
        [System.IO.File]::ReadAllBytes($first) | Should -Be ([byte[]](1, 2, 3))
        Test-Path -LiteralPath "$($result.path).part" | Should -BeTrue
    }

    It 'gives two links with one name their own .part' {
        $one = Invoke-Link 'http://x/a/tool.zip' $script:Folder
        $two = Invoke-Link 'http://x/b/tool.zip' $script:Folder
        $one.path | Should -Be (Join-Path $script:Folder 'tool.zip')
        $two.path | Should -Be (Join-Path $script:Folder 'tool (2).zip')
    }

    It 'reports upToDate for the same name and size and starts nothing' {
        New-Item -ItemType Directory -Path $script:Folder | Out-Null
        $path = Join-Path $script:Folder 'tool.zip'
        [System.IO.File]::WriteAllBytes($path, (New-DlTestBytes -Length 10))
        $result = Invoke-Link 'http://x/tool.zip' $script:Folder
        $result.status | Should -Be 'upToDate'
        $result.paths | Should -Be @($path)
        $result.message | Should -BeLike "*$path*"
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 0 -Exactly
    }

    It 'returns the running job for the same link, and restarts it after a failure' {
        $first = Invoke-Link 'http://x/tool.zip' $script:Folder
        $again = Invoke-Link 'http://x/tool.zip' $script:Folder
        $again.status | Should -Be 'started'
        $again.jobId | Should -Be $first.jobId
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly
        InModuleScope DlScripts -Parameters @{ Id = $first.jobId } { Complete-DlJob -Job (Get-DlJobRecord -Id $Id) -Status failed -Message 'boom' }
        $retry = Invoke-Link 'http://x/tool.zip' $script:Folder
        $retry.jobId | Should -Be $first.jobId
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 2 -Exactly
        @(Get-ChildItem -LiteralPath $script:Folder).Count | Should -Be 1
    }

    It 'resumes a paused job for the same link through Resume-DlJob' {
        $first = Invoke-Link 'http://x/tool.zip' $script:Folder
        InModuleScope DlScripts -Parameters @{ Id = $first.jobId } {
            $job = Get-DlJobRecord -Id $Id
            $job.status = 'paused'
            Save-DlJob -Job $job
        }
        $again = Invoke-Link 'http://x/tool.zip' $script:Folder
        $again.jobId | Should -Be $first.jobId
        (InModuleScope DlScripts -Parameters @{ Id = $first.jobId } { (Get-DlJobRecord -Id $Id).status }) | Should -Be 'pending'
        Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 2 -Exactly
    }
}

Describe 'Invoke-DlLinkJob' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Folder = Join-Path $script:Root 'Downloads'
        $script:Path = Join-Path $script:Folder 'tool.zip'
        $script:Payload = New-DlTestBytes -Length 5000
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        $script:Handler = Use-DlFakeHttp
        $script:Handler.Payload = $script:Payload
        New-Item -ItemType Directory -Path $script:Folder | Out-Null
    }
    AfterEach {
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    BeforeAll {
        function script:New-LinkJob {
            param([long]$Size = 5000)
            InModuleScope DlScripts -Parameters @{ Folder = $script:Folder; Path = $script:Path; Size = $Size } {
                New-DlJob -Tool 'link' -Title 'tool.zip' -Destination $Folder -Unit bytes -Total $Size -State @{ url = 'http://x/tool.zip'; path = $Path; sizeBytes = $Size }
            }
        }
    }

    It 'saves the real bytes, drops the .part and completes' {
        [System.IO.File]::WriteAllBytes("$($script:Path).part", [byte[]]@())
        $run = Invoke-Worker (New-LinkJob).id
        $run.Outcome.Status | Should -Be 'completed'
        $run.Outcome.Message | Should -Be "Saved to $($script:Path)"
        [System.IO.File]::ReadAllBytes($script:Path) | Should -Be $script:Payload
        Test-Path -LiteralPath "$($script:Path).part" | Should -BeFalse
        $run.Job.progress.done | Should -Be 5000
    }

    It 'fails and saves nothing when the link now gives a web page' {
        $script:Handler.AddRoute('.', (New-DlFakeResponse -Text '<html>log in</html>' -ContentType 'text/html'))
        $id = (New-LinkJob).id
        { Invoke-Worker $id } | Should -Throw '*web page*'
        Test-Path -LiteralPath $script:Path | Should -BeFalse
        $script:Handler.GetRequests().Count | Should -Be 1
    }

    It 'drops an old .part when the file behind the link changed size' {
        [System.IO.File]::WriteAllBytes("$($script:Path).part", [byte[]](9, 9, 9, 9))
        $run = Invoke-Worker (New-LinkJob -Size 3000).id
        $run.Outcome.Status | Should -Be 'completed'
        [System.IO.File]::ReadAllBytes($script:Path) | Should -Be $script:Payload
        $script:Handler.GetRequests().Count | Should -Be 2
        $script:Handler.GetRequests()[1].Range | Should -BeNullOrEmpty
    }

    It 'resumes a .part when the size is unchanged' {
        [System.IO.File]::WriteAllBytes("$($script:Path).part", [byte[]]$script:Payload[0..1999])
        $run = Invoke-Worker (New-LinkJob).id
        $run.Outcome.Status | Should -Be 'completed'
        [System.IO.File]::ReadAllBytes($script:Path) | Should -Be $script:Payload
        $script:Handler.GetRequests()[1].Range | Should -Be 'bytes=2000-'
    }
}

Describe 'Invoke-DlLinkControl' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Path = Join-Path $script:Root 'tool.zip'
        [System.IO.File]::WriteAllBytes("$script:Path.part", [byte[]](1, 2))
        [System.IO.File]::WriteAllBytes($script:Path, [byte[]](3))
        $script:Job = [pscustomobject]@{ state = [pscustomobject]@{ path = $script:Path } }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'removes the .part and keeps a finished file' {
        InModuleScope DlScripts -Parameters @{ Job = $script:Job } { Invoke-DlLinkControl -Job $Job -Action remove }
        Test-Path -LiteralPath "$script:Path.part" | Should -BeFalse
        Test-Path -LiteralPath $script:Path | Should -BeTrue
    }

    It 'leaves the .part alone for check and pause' {
        foreach ($action in 'check', 'pause') {
            InModuleScope DlScripts -Parameters @{ Job = $script:Job; Action = $action } { Invoke-DlLinkControl -Job $Job -Action $Action }
        }
        Test-Path -LiteralPath "$script:Path.part" | Should -BeTrue
    }

    It 'is the control function the link command registers' {
        (InModuleScope DlScripts { (Get-DlCommand -Name 'link').Control }) | Should -Be 'Invoke-DlLinkControl'
    }
}
