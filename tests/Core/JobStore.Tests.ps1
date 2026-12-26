BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    InModuleScope DlScripts {
        function script:Invoke-JobTestOk {
            param($Job)
            Write-DlLog -Level INFO -Message "working on $($Job.id)"
            @{ Status = 'completed'; Message = 'all done' }
        }
        function script:Invoke-JobTestFailed {
            param($Job)
            @{ Status = 'failed'; Message = 'nothing matched' }
        }
        function script:Invoke-JobTestThrows {
            param($Job)
            throw 'worker blew up'
        }
        function script:Invoke-JobTestInvalid {
            param($Job)
            'not an outcome'
        }
        Register-DlCommand -Name 'jobtest-ok' -Function 'F' -Summary 's' -Worker 'Invoke-JobTestOk'
        Register-DlCommand -Name 'jobtest-failed' -Function 'F' -Summary 's' -Worker 'Invoke-JobTestFailed'
        Register-DlCommand -Name 'jobtest-throws' -Function 'F' -Summary 's' -Worker 'Invoke-JobTestThrows'
        Register-DlCommand -Name 'jobtest-invalid' -Function 'F' -Summary 's' -Worker 'Invoke-JobTestInvalid'
        Register-DlCommand -Name 'jobtest-noworker' -Function 'F' -Summary 's'
    }
}

Describe 'Job store' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $clock = @{ Now = [datetime]::UtcNow }
        Mock -ModuleName DlScripts Get-DlUtcNow { $clock.Now }
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -ShowDebug:$false -Quiet:$true -FilePath '' }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    Context 'New-DlJob and Save-DlJob' {
        It 'creates a pending job with a 12-hex id and writes it as UTF-8 without BOM' {
            $job = InModuleScope DlScripts { New-DlJob -Tool 'tv' -Title "Show $([char]0xE9)" -Destination 'D:\TV' -Unit bytes -Total 1000 -State @{ episode = 3 } }
            $job.id | Should -Match '^[0-9a-f]{12}$'
            $job.status | Should -Be 'pending'
            $job.pid | Should -Be 0
            $job.startedAt | Should -BeNullOrEmpty
            $path = Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($job.id).json"
            $bytes = [System.IO.File]::ReadAllBytes($path)
            $bytes[0] | Should -Be ([byte][char]'{')
            $stored = [System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
            $stored.schema | Should -Be 1
            $stored.title | Should -Be "Show $([char]0xE9)"
            $stored.progress.unit | Should -Be 'bytes'
            $stored.progress.total | Should -Be 1000
            $stored.state.episode | Should -Be 3
            # The raw text: PowerShell 7's ConvertFrom-Json turns the timestamp into a date.
            [System.Text.Encoding]::UTF8.GetString($bytes) | Should -Match '"createdAt":\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{7}Z"'
            @($stored.PSObject.Properties.Name) | Should -Be @('schema', 'id', 'tool', 'title', 'status', 'message', 'pid', 'createdAt', 'startedAt', 'updatedAt', 'completedAt', 'destination', 'progress', 'state')
        }

        It 'replaces the file atomically and leaves no temp file' {
            $job = InModuleScope DlScripts { New-DlJob -Tool 'tv' -Title 't' -Destination 'd' -Unit items }
            $clock.Now = $clock.Now.AddMinutes(5)
            InModuleScope DlScripts -Parameters @{ Job = $job } { $Job.message = 'changed'; Save-DlJob -Job $Job }
            $folder = Join-Path (Join-Path $script:Root 'data') 'jobs'
            @(Get-ChildItem -LiteralPath $folder -Filter '*.tmp').Count | Should -Be 0
            $stored = Get-Content -LiteralPath (Join-Path $folder "$($job.id).json") -Raw | ConvertFrom-Json
            $stored.message | Should -Be 'changed'
            $stored.updatedAt | Should -Not -Be $stored.createdAt
        }

        It 'retries a replace a reader is blocking, then succeeds' {
            $job = InModuleScope DlScripts { New-DlJob -Tool 'tv' -Title 'before' -Destination 'd' -Unit items }
            $calls = @{ Publish = 0 }
            Mock -ModuleName DlScripts Wait-DlDelay { }
            Mock -ModuleName DlScripts Publish-DlJobFile {
                $calls.Publish++
                if ($calls.Publish -le 2) { throw (New-Object System.IO.IOException -ArgumentList 'in use') }
                [System.IO.File]::Replace($Temp, $Path, [NullString]::Value)
            }
            InModuleScope DlScripts -Parameters @{ Job = $job } { $Job.title = 'after'; Save-DlJob -Job $Job }
            $calls.Publish | Should -Be 3
            Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 2 -Exactly -ParameterFilter { $Seconds -eq 0.1 }
            InModuleScope DlScripts -Parameters @{ Id = $job.id } { (Get-DlJobRecord -Id $Id).title } | Should -Be 'after'
        }

        It 'gives up after 5 attempts' {
            $job = InModuleScope DlScripts { New-DlJob -Tool 'tv' -Title 'before' -Destination 'd' -Unit items }
            Mock -ModuleName DlScripts Wait-DlDelay { }
            Mock -ModuleName DlScripts Publish-DlJobFile { throw (New-Object System.IO.IOException -ArgumentList 'in use') }
            { InModuleScope DlScripts -Parameters @{ Job = $job } { Save-DlJob -Job $Job } } | Should -Throw '*in use*'
            Should -Invoke -ModuleName DlScripts Publish-DlJobFile -Times 5 -Exactly
            Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 4 -Exactly
        }

        It 'retries when a real reader holds the file' -Skip:(-not $IsWindows -and $PSVersionTable.PSVersion.Major -ge 6) {
            $job = InModuleScope DlScripts { New-DlJob -Tool 'tv' -Title 'before' -Destination 'd' -Unit items }
            $path = Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($job.id).json"
            $held = @{ Stream = [System.IO.File]::Open($path, 'Open', 'Read', 'None') }
            Mock -ModuleName DlScripts Wait-DlDelay { $held.Stream.Dispose() }
            InModuleScope DlScripts -Parameters @{ Job = $job } { $Job.title = 'after'; Save-DlJob -Job $Job }
            Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 1 -Exactly
            (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).title | Should -Be 'after'
        }

        It 'keeps the previous file when writing the new one fails' {
            $job = InModuleScope DlScripts { New-DlJob -Tool 'tv' -Title 'before' -Destination 'd' -Unit items }
            Mock -ModuleName DlScripts Write-DlTextFile { throw 'disk full' }
            { InModuleScope DlScripts -Parameters @{ Job = $job } { $Job.title = 'after'; Save-DlJob -Job $Job } } | Should -Throw '*disk full*'
            $path = Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($job.id).json"
            (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).title | Should -Be 'before'
        }

        It 'does not persist effectiveStatus' {
            $job = InModuleScope DlScripts { New-DlJob -Tool 'tv' -Title 't' -Destination 'd' -Unit items }
            $read = InModuleScope DlScripts -Parameters @{ Id = $job.id } { $loaded = Get-DlJob -Id $Id; Save-DlJob -Job $loaded; $loaded }
            $read.effectiveStatus | Should -Be 'pending'
            $path = Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($job.id).json"
            (Get-Content -LiteralPath $path -Raw) | Should -Not -Match 'effectiveStatus'
        }
    }

    Context 'Get-DlJob' {
        It 'throws FileNotFoundException for an unknown or malformed id' {
            $failure = InModuleScope DlScripts { try { Get-DlJob -Id '0123456789ab'; $null } catch { $_.Exception } }
            $failure | Should -BeOfType ([System.IO.FileNotFoundException])
            $failure.Message | Should -Be "Job '0123456789ab' not found."
            { InModuleScope DlScripts { Get-DlJob -Id '..\..\x' } } | Should -Throw '*not found*'
        }

        It 'lists jobs newest first and skips a corrupt file with a warning' {
            Mock -ModuleName DlScripts Write-DlLog { }
            $ids = InModuleScope DlScripts -Parameters @{ Clock = $clock } {
                $first = New-DlJob -Tool 'a' -Title 'first' -Destination 'd' -Unit items
                $Clock.Now = $Clock.Now.AddMinutes(1)
                $second = New-DlJob -Tool 'b' -Title 'second' -Destination 'd' -Unit items
                @($first.id, $second.id)
            }
            [System.IO.File]::WriteAllText((Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') 'ffffffffffff.json'), '{ broken')
            $list = InModuleScope DlScripts { @(Get-DlJobList) }
            @($list | ForEach-Object { $_.id }) | Should -Be @($ids[1], $ids[0])
            $list[0].effectiveStatus | Should -Be 'pending'
            Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'WARN' -and $Message -like '*ffffffffffff.json*' } -Times 1 -Exactly
        }
    }

    Context 'effective status' {
        BeforeEach {
            $script:Job = InModuleScope DlScripts {
                $job = New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit items
                $job.status = 'running'
                $job.pid = 4242
                $job.startedAt = Format-DlTimestamp -Date ([datetime]::UtcNow.AddMinutes(-10))
                Save-DlJob -Job $job
                $job
            }
        }

        It 'is orphaned when the pid is dead' {
            Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
            (InModuleScope DlScripts -Parameters @{ Id = $script:Job.id } { (Get-DlJob -Id $Id).effectiveStatus }) | Should -Be 'orphaned'
        }

        It 'stays running when the process started before the worker claimed the job' {
            Mock -ModuleName DlScripts Get-DlProcessStartTime { [datetime]::UtcNow.AddMinutes(-11) }
            (InModuleScope DlScripts -Parameters @{ Id = $script:Job.id } { (Get-DlJob -Id $Id).effectiveStatus }) | Should -Be 'running'
        }

        It 'stays running when the process started within 5 seconds after the claim' {
            Mock -ModuleName DlScripts Get-DlProcessStartTime { [datetime]::UtcNow.AddMinutes(-10).AddSeconds(4) }
            (InModuleScope DlScripts -Parameters @{ Id = $script:Job.id } { (Get-DlJob -Id $Id).effectiveStatus }) | Should -Be 'running'
        }

        It 'is orphaned when the pid was reused by a process that started later' {
            Mock -ModuleName DlScripts Get-DlProcessStartTime { [datetime]::UtcNow.AddMinutes(-10).AddSeconds(6) }
            (InModuleScope DlScripts -Parameters @{ Id = $script:Job.id } { (Get-DlJob -Id $Id).effectiveStatus }) | Should -Be 'orphaned'
        }

        It 'keeps an unclaimed pid-0 job pending within the spawn grace and orphans it after' -TestCases @(
            @{ Seconds = 119; Expected = 'pending' }
            @{ Seconds = 121; Expected = 'orphaned' }
        ) {
            $id = InModuleScope DlScripts { (New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit items).id }
            $clock.Now = $clock.Now.AddSeconds($Seconds)
            (InModuleScope DlScripts -Parameters @{ Id = $id } { (Get-DlJob -Id $Id).effectiveStatus }) | Should -Be $Expected
        }

        It 'measures the spawn grace from the last save, not from creation' {
            $id = InModuleScope DlScripts { (New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit items).id }
            $clock.Now = $clock.Now.AddDays(3)
            (InModuleScope DlScripts -Parameters @{ Id = $id } { (Get-DlJob -Id $Id).effectiveStatus }) | Should -Be 'orphaned'
            InModuleScope DlScripts -Parameters @{ Id = $id } { Save-DlJob -Job (Get-DlJobRecord -Id $Id) }
            $clock.Now = $clock.Now.AddSeconds(30)
            (InModuleScope DlScripts -Parameters @{ Id = $id } { (Get-DlJob -Id $Id).effectiveStatus }) | Should -Be 'pending'
        }

        It 'reports a paused job as paused, never orphaned' {
            Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
            $clock.Now = $clock.Now.AddDays(3)
            $status = InModuleScope DlScripts -Parameters @{ Job = $script:Job } {
                $Job.status = 'paused'
                $Job.pid = 0
                Save-DlJob -Job $Job
                (Get-DlJob -Id $Job.id).effectiveStatus
            }
            $status | Should -Be 'paused'
        }

        It 'never reports a finished job as orphaned' {
            Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
            $status = InModuleScope DlScripts -Parameters @{ Job = $script:Job } {
                Complete-DlJob -Job $Job -Status completed -Message 'ok'
                (Get-DlJob -Id $Job.id).effectiveStatus
            }
            $status | Should -Be 'completed'
        }

        It 'does not call a pending job without a pid orphaned' {
            $status = InModuleScope DlScripts { $fresh = New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit items; (Get-DlJob -Id $fresh.id).effectiveStatus }
            $status | Should -Be 'pending'
        }

        It 'sees the real current process as alive' {
            $status = InModuleScope DlScripts -Parameters @{ Job = $script:Job } {
                $Job.pid = $PID
                $Job.startedAt = Format-DlTimestamp -Date ([datetime]::UtcNow)
                Save-DlJob -Job $Job
                (Get-DlJob -Id $Job.id).effectiveStatus
            }
            $status | Should -Be 'running'
        }
    }

    Context 'Retention' {
        BeforeAll {
            function Set-KeepDays {
                param([int]$Days)
                New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
                [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), "{ `"jobs`": { `"keepDays`": $Days } }")
                InModuleScope DlScripts { Clear-DlConfigCache }
            }
        }
        BeforeEach {
            # A long window while the fixtures are made, so creating one job does not delete another.
            Set-KeepDays -Days 3650
            $script:Ids = InModuleScope DlScripts -Parameters @{ Clock = $clock } {
                $real = $Clock.Now
                $Clock.Now = $real.AddDays(-30)
                $oldDone = New-DlJob -Tool 'a' -Title 'old done' -Destination 'd' -Unit items
                Complete-DlJob -Job $oldDone -Status completed -Message 'x'
                $oldFailed = New-DlJob -Tool 'a' -Title 'old failed' -Destination 'd' -Unit items
                Complete-DlJob -Job $oldFailed -Status failed -Message 'x'
                $oldRunning = New-DlJob -Tool 'a' -Title 'old running' -Destination 'd' -Unit items
                $oldRunning.status = 'running'
                Save-DlJob -Job $oldRunning
                $Clock.Now = $real.AddDays(-2)
                $recent = New-DlJob -Tool 'a' -Title 'recent done' -Destination 'd' -Unit items
                Complete-DlJob -Job $recent -Status completed -Message 'x'
                $Clock.Now = $real
                foreach ($job in @($oldDone, $oldFailed)) { Write-DlTextFile -Path (Get-DlJobLogPath -Id $job.id) -Content 'log' }
                @{ OldDone = $oldDone.id; OldFailed = $oldFailed.id; OldRunning = $oldRunning.id; Recent = $recent.id }
            }
        }

        It 'removes finished jobs older than the window with their logs, keeping the rest' {
            InModuleScope DlScripts { Remove-DlExpiredJob -KeepDays 7 }
            $folder = Join-Path (Join-Path $script:Root 'data') 'jobs'
            Test-Path (Join-Path $folder "$($script:Ids.OldDone).json") | Should -BeFalse
            Test-Path (Join-Path $folder "$($script:Ids.OldDone).log") | Should -BeFalse
            Test-Path (Join-Path $folder "$($script:Ids.OldFailed).json") | Should -BeFalse
            Test-Path (Join-Path $folder "$($script:Ids.OldRunning).json") | Should -BeTrue
            Test-Path (Join-Path $folder "$($script:Ids.Recent).json") | Should -BeTrue
        }

        It 'never expires a paused job, however old' {
            $id = InModuleScope DlScripts -Parameters @{ Clock = $clock } {
                $real = $Clock.Now
                $Clock.Now = $real.AddDays(-30)
                $job = New-DlJob -Tool 'a' -Title 'old paused' -Destination 'd' -Unit items
                $job.status = 'paused'
                Save-DlJob -Job $job
                $Clock.Now = $real
                Remove-DlExpiredJob -KeepDays 7
                $job.id
            }
            Test-Path (Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$id.json") | Should -BeTrue
        }

        It 'deletes the job file, its log and a leftover temp file' {
            $folder = Join-Path (Join-Path $script:Root 'data') 'jobs'
            $id = $script:Ids.OldDone
            [System.IO.File]::WriteAllText((Join-Path $folder "$id.json.tmp"), 'x')
            InModuleScope DlScripts -Parameters @{ Id = $id } { Remove-DlJobFile -Id $Id }
            @(Get-ChildItem -LiteralPath $folder -Filter "$id*").Count | Should -Be 0
        }

        It 'runs when a new job is created, using jobs.keepDays' {
            Set-KeepDays -Days 7
            InModuleScope DlScripts { New-DlJob -Tool 'a' -Title 'new' -Destination 'd' -Unit items | Out-Null }
            $folder = Join-Path (Join-Path $script:Root 'data') 'jobs'
            Test-Path (Join-Path $folder "$($script:Ids.OldDone).json") | Should -BeFalse
            Test-Path (Join-Path $folder "$($script:Ids.Recent).json") | Should -BeTrue
        }

        It 'reads the window from config' {
            Set-KeepDays -Days 1
            InModuleScope DlScripts { New-DlJob -Tool 'a' -Title 'new' -Destination 'd' -Unit items | Out-Null }
            Test-Path (Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($script:Ids.Recent).json") | Should -BeFalse
        }
    }

    Context 'Get-DlJobLogTail' {
        It 'returns the last lines of the log' {
            $tail = InModuleScope DlScripts {
                $job = New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit items
                Write-DlTextFile -Path (Get-DlJobLogPath -Id $job.id) -Content ((1..30 | ForEach-Object { "line $_" }) -join "`r`n")
                Get-DlJobLogTail -Id $job.id -Count 3
            }
            $tail | Should -Be @('line 28', 'line 29', 'line 30')
        }

        It 'returns nothing when there is no log' {
            @(InModuleScope DlScripts { Get-DlJobLogTail -Id 'aaaaaaaaaaaa' }).Count | Should -Be 0
        }
    }
}
