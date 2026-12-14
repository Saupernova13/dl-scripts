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
            $stored.createdAt | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{7}Z$'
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

    Context 'Update-DlJobProgress' {
        BeforeEach {
            $script:Job = InModuleScope DlScripts { New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit bytes -Total 11000 }
        }

        It 'tracks done, current and message and estimates speed and ETA' {
            $job = $script:Job
            InModuleScope DlScripts -Parameters @{ Job = $job; Clock = $clock } {
                Update-DlJobProgress -Job $Job -Done 0 -Force
                $Clock.Now = $Clock.Now.AddSeconds(1)
                Update-DlJobProgress -Job $Job -Done 1000 -Current 'file one' -Message 'going' -Force
            }
            $job.progress.done | Should -Be 1000
            $job.progress.current | Should -Be 'file one'
            $job.message | Should -Be 'going'
            $job.progress.speedBps | Should -Be 1000
            $job.progress.etaSec | Should -Be 10
        }

        It 'smooths the speed with a moving average' {
            $job = $script:Job
            InModuleScope DlScripts -Parameters @{ Job = $job; Clock = $clock } {
                Update-DlJobProgress -Job $Job -Done 0 -Force
                $Clock.Now = $Clock.Now.AddSeconds(1)
                Update-DlJobProgress -Job $Job -Done 1000 -Force
                $Clock.Now = $Clock.Now.AddSeconds(1)
                Update-DlJobProgress -Job $Job -Done 3000 -Force
            }
            $job.progress.speedBps | Should -BeGreaterThan 1000
            $job.progress.speedBps | Should -BeLessThan 1200
        }

        It 'saves at most once a second unless forced' {
            Mock -ModuleName DlScripts Save-DlJob { }
            $job = $script:Job
            InModuleScope DlScripts -Parameters @{ Job = $job; Clock = $clock } {
                Update-DlJobProgress -Job $Job -Done 10
                Update-DlJobProgress -Job $Job -Done 20
                $Clock.Now = $Clock.Now.AddMilliseconds(1500)
                Update-DlJobProgress -Job $Job -Done 30
                Update-DlJobProgress -Job $Job -Done 40 -Force
            }
            Should -Invoke -ModuleName DlScripts Save-DlJob -Times 3 -Exactly
        }

        It 'loses a tick to a sharing violation but not a forced save' {
            Mock -ModuleName DlScripts Save-DlJob { throw (New-Object System.IO.IOException('in use')) }
            Mock -ModuleName DlScripts Write-DlLog { }
            $job = $script:Job
            { InModuleScope DlScripts -Parameters @{ Job = $job } { Update-DlJobProgress -Job $Job -Done 10 } } | Should -Not -Throw
            Should -Invoke -ModuleName DlScripts Write-DlLog -ParameterFilter { $Level -eq 'DEBUG' -and $Message -like '*in use*' } -Times 1 -Exactly
            { InModuleScope DlScripts -Parameters @{ Job = $job } { Update-DlJobProgress -Job $Job -Done 20 -Force } } | Should -Throw '*in use*'
        }

        It 'reports no speed or ETA for an item job' {
            $items = InModuleScope DlScripts -Parameters @{ Clock = $clock } {
                $job = New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit items -Total 5
                Update-DlJobProgress -Job $job -Done 1 -Force
                $Clock.Now = $Clock.Now.AddSeconds(2)
                Update-DlJobProgress -Job $job -Done 3 -Force
                $job
            }
            $items.progress.speedBps | Should -Be 0
            $items.progress.etaSec | Should -BeNullOrEmpty
        }
    }

    Context 'Complete-DlJob' {
        It 'records the outcome and clears the live fields' {
            $job = InModuleScope DlScripts {
                $job = New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit bytes -Total 100
                $job.progress.speedBps = 55
                $job.progress.current = 'x'
                Complete-DlJob -Job $job -Status failed -Message 'no luck'
                Get-DlJob -Id $job.id
            }
            $job.status | Should -Be 'failed'
            $job.message | Should -Be 'no luck'
            $job.completedAt | Should -Not -BeNullOrEmpty
            $job.progress.speedBps | Should -Be 0
            $job.progress.current | Should -Be ''
        }
    }

    Context 'Start-DlJob' {
        It 'starts dl.ps1 resume with the job id detached, with the running PowerShell' {
            $captured = @{}
            Mock -ModuleName DlScripts Start-DlDetachedProcess { $captured.Name = $Name; $captured.Args = $ArgumentList; $captured.File = $FilePath; 777 }
            $job = InModuleScope DlScripts { New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit items }
            $result = InModuleScope DlScripts -Parameters @{ Job = $job } { Start-DlJob -Job $Job }
            $result | Should -Be 777
            $captured.Name | Should -Be $job.id
            $captured.File | Should -Be (InModuleScope DlScripts { Get-DlPowerShellPath })
            $captured.Args | Should -Contain '-NoProfile'
            $captured.Args[-2] | Should -Be 'resume'
            $captured.Args[-1] | Should -Be $job.id
            $script = $captured.Args[$captured.Args.IndexOf('-File') + 1]
            Split-Path -Leaf $script | Should -Be 'dl.ps1'
            Split-Path -Parent $script | Should -Be (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
        }
    }
    Context 'Invoke-DlJobWorker' {
        BeforeEach {
            $script:LogFile = $null
            $script:Run = {
                param($Tool)
                InModuleScope DlScripts -Parameters @{ Tool = $Tool } {
                    $job = New-DlJob -Tool $Tool -Title 't' -Destination 'd' -Unit items
                    Invoke-DlJobWorker -Id $job.id | Out-Null
                    Get-DlJobRecord -Id $job.id
                }
            }
        }
        AfterEach { InModuleScope DlScripts { Set-DlLogOption -FilePath '' } }

        It 'claims the job, runs the worker and records completion with its log' {
            $job = & $script:Run 'jobtest-ok'
            $job.status | Should -Be 'completed'
            $job.message | Should -Be 'all done'
            $job.pid | Should -Be $PID
            $job.startedAt | Should -Not -BeNullOrEmpty
            $job.completedAt | Should -Not -BeNullOrEmpty
            $log = Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($job.id).log"
            [System.IO.File]::ReadAllText($log) | Should -Match "\[INFO\] working on $($job.id)"
        }

        It 'marks the job failed when the worker says so' {
            $job = & $script:Run 'jobtest-failed'
            $job.status | Should -Be 'failed'
            $job.message | Should -Be 'nothing matched'
        }

        It 'marks the job failed with the message when the worker throws' {
            $job = & $script:Run 'jobtest-throws'
            $job.status | Should -Be 'failed'
            $job.message | Should -Be 'worker blew up'
            $log = Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($job.id).log"
            [System.IO.File]::ReadAllText($log) | Should -Match '\[ERROR\] worker blew up'
        }

        It 'fails a job whose worker returns something else' {
            $job = & $script:Run 'jobtest-invalid'
            $job.status | Should -Be 'failed'
            $job.message | Should -BeLike "*must return @{ Status*"
        }

        It 'fails a job whose command has no worker' {
            $job = & $script:Run 'jobtest-noworker'
            $job.status | Should -Be 'failed'
            $job.message | Should -BeLike '*has no worker*'
        }

        It 'fails a job whose tool is not registered' {
            $job = & $script:Run 'not-a-tool'
            $job.status | Should -Be 'failed'
            $job.message | Should -BeLike "Unknown command 'not-a-tool'*"
        }

        It 'never leaves a job running' {
            foreach ($tool in 'jobtest-ok', 'jobtest-failed', 'jobtest-throws', 'jobtest-invalid') {
                (& $script:Run $tool).status | Should -Not -Be 'running'
            }
        }

        It 'does not rerun a completed job' {
            $job = & $script:Run 'jobtest-ok'
            InModuleScope DlScripts -Parameters @{ Id = $job.id } { Invoke-DlJobWorker -Id $Id | Out-Null }
            $after = InModuleScope DlScripts -Parameters @{ Id = $job.id } { Get-DlJobRecord -Id $Id }
            $after.startedAt | Should -Be $job.startedAt
            $log = Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($job.id).log"
            @(Select-String -LiteralPath $log -Pattern 'working on').Count | Should -Be 1
        }

        It 'reruns a failed job and resets its claim' {
            $failed = & $script:Run 'jobtest-failed'
            $failed.status | Should -Be 'failed'
            $clock.Now = $clock.Now.AddMinutes(5)
            $rerun = InModuleScope DlScripts -Parameters @{ Id = $failed.id } {
                $job = Get-DlJobRecord -Id $Id
                $job.tool = 'jobtest-ok'
                Save-DlJob -Job $job
                Invoke-DlJobWorker -Id $Id | Out-Null
                Get-DlJobRecord -Id $Id
            }
            $rerun.status | Should -Be 'completed'
            $rerun.startedAt | Should -Not -Be $failed.startedAt
        }
        It 'throws for an unknown job id' {
            { InModuleScope DlScripts { Invoke-DlJobWorker -Id 'aaaaaaaaaaaa' } } | Should -Throw '*not found*'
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
