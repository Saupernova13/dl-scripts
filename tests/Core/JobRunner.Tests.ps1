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
        $script:ControlLog = [System.Collections.ArrayList]::new()
        function script:Invoke-JobTestControl {
            param($Job, $Action)
            [void]$script:ControlLog.Add($Action)
            if ($Action -eq 'check' -and $Job.title -eq 'refuse') { throw 'not now' }
        }
        Register-DlCommand -Name 'jobtest-ctl' -Function 'F' -Summary 's' -Worker 'Invoke-JobTestOk' -Control 'Invoke-JobTestControl'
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

        It 'estimates speed and ETA for a file over 2 GiB' {
            $job = InModuleScope DlScripts { New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit bytes -Total ([double]37846699548) }
            InModuleScope DlScripts -Parameters @{ Job = $job; Clock = $clock } {
                Update-DlJobProgress -Job $Job -Done 0 -Force
                $Clock.Now = $Clock.Now.AddSeconds(1)
                Update-DlJobProgress -Job $Job -Done 25593131951 -Force
            }
            $job.progress.speedBps | Should -Be 25593131951
            $job.progress.etaSec | Should -Be 1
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
            $seen = InModuleScope DlScripts -Parameters @{ Job = $script:Job; Clock = $clock } {
                Update-DlJobProgress -Job $Job -Done 10
                (Get-DlJobRecord -Id $Job.id).progress.done
                Update-DlJobProgress -Job $Job -Done 20
                (Get-DlJobRecord -Id $Job.id).progress.done
                $Clock.Now = $Clock.Now.AddMilliseconds(1500)
                Update-DlJobProgress -Job $Job -Done 30
                (Get-DlJobRecord -Id $Job.id).progress.done
                Update-DlJobProgress -Job $Job -Done 40 -Force
                (Get-DlJobRecord -Id $Job.id).progress.done
            }
            $seen | Should -Be @(10, 10, 30, 40)
        }

        It 'loses a tick to a sharing violation but not a forced save' -Skip:($env:OS -ne 'Windows_NT') {
            Mock -ModuleName DlScripts Wait-DlDelay { }
            $job = $script:Job
            $log = Join-Path $script:Root 'dl.log'
            InModuleScope DlScripts -Parameters @{ Log = $log } { param($Log) Set-DlLogOption -FilePath $Log }
            $held = [System.IO.File]::Open((Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$($job.id).json"), 'Open', 'Read', 'None')
            try {
                { InModuleScope DlScripts -Parameters @{ Job = $job } { Update-DlJobProgress -Job $Job -Done 10 } } | Should -Not -Throw
                @(@(Get-Content -LiteralPath $log) -like "*``[DEBUG``]*job $($job.id) was not saved this tick*").Count | Should -Be 1
                { InModuleScope DlScripts -Parameters @{ Job = $job } { Update-DlJobProgress -Job $Job -Done 20 -Force } } | Should -Throw
            } finally {
                $held.Dispose()
                InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
            }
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
        It 'starts dl.ps1 worker with the job id detached, with the running PowerShell' {
            $captured = @{}
            Mock -ModuleName DlScripts Start-DlDetachedProcess { $captured.Name = $Name; $captured.Args = $ArgumentList; $captured.File = $FilePath; 777 }
            $job = InModuleScope DlScripts { New-DlJob -Tool 'a' -Title 't' -Destination 'd' -Unit items }
            $result = InModuleScope DlScripts -Parameters @{ Job = $job } { Start-DlJob -Job $Job }
            $result | Should -Be 777
            $captured.Name | Should -Be $job.id
            $captured.File | Should -Be (InModuleScope DlScripts { Get-DlPowerShellPath })
            $captured.Args | Should -Contain '-NoProfile'
            $captured.Args[-2] | Should -Be 'worker'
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

        It 'refuses a job whose worker is alive in another process' {
            $id = InModuleScope DlScripts {
                $job = New-DlJob -Tool 'jobtest-ok' -Title 't' -Destination 'd' -Unit items
                $job.status = 'running'
                $job.pid = $PID + 1
                $job.startedAt = Format-DlTimestamp -Date ([datetime]::UtcNow.AddMinutes(-10))
                Save-DlJob -Job $job
                $job.id
            }
            Mock -ModuleName DlScripts Get-DlProcessStartTime { [datetime]::UtcNow.AddMinutes(-11) }
            { InModuleScope DlScripts -Parameters @{ Id = $id } { Invoke-DlJobWorker -Id $Id } } |
                Should -Throw "Job $id is already running in process $($PID + 1)."
            InModuleScope DlScripts -Parameters @{ Id = $id } { (Get-DlJobRecord -Id $Id).status } | Should -Be 'running'
        }

        It 'takes over a running job whose worker is dead' {
            $id = InModuleScope DlScripts {
                $job = New-DlJob -Tool 'jobtest-ok' -Title 't' -Destination 'd' -Unit items
                $job.status = 'running'
                $job.pid = $PID + 1
                Save-DlJob -Job $job
                $job.id
            }
            Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
            InModuleScope DlScripts -Parameters @{ Id = $id } { Invoke-DlJobWorker -Id $Id | Out-Null; (Get-DlJobRecord -Id $Id).status } | Should -Be 'completed'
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

    Context 'pausing, resuming and removing' {
        BeforeEach {
            InModuleScope DlScripts { $script:ControlLog.Clear() }
            # A worker that is alive: its process started before it claimed the job.
            Mock -ModuleName DlScripts Get-DlProcessStartTime { [datetime]::UtcNow.AddMinutes(-11) }
            Mock -ModuleName DlScripts Start-DlDetachedProcess { 1 }
            $script:Make = {
                param([string]$Status, [int]$WorkerPid = 0, [string]$Title = 'film')
                InModuleScope DlScripts -Parameters @{ Status = $Status; WorkerPid = $WorkerPid; Title = $Title } {
                    $job = New-DlJob -Tool 'jobtest-ctl' -Title $Title -Destination 'd' -Unit bytes -Total 100
                    $job.status = $Status
                    $job.pid = $WorkerPid
                    $job.startedAt = Format-DlTimestamp -Date ([datetime]::UtcNow.AddMinutes(-10))
                    $job.message = 'from last time'
                    $job.progress.speedBps = 500
                    $job.progress.etaSec = 9
                    Save-DlJob -Job $job
                    $job.id
                }
            }
            $script:Record = { param($Id) InModuleScope DlScripts -Parameters @{ Id = $Id } { Get-DlJobRecord -Id $Id } }
        }

        It 'stops the process tree of a live worker with the job id as the command text' {
            Mock -ModuleName DlScripts Stop-DlProcessTree { }
            $id = & $script:Make 'running' 4242
            InModuleScope DlScripts -Parameters @{ Id = $id } { Stop-DlJobWorker -Job (Get-DlJob -Id $Id) }
            Should -Invoke -ModuleName DlScripts Stop-DlProcessTree -Times 1 -Exactly -ParameterFilter { $ProcessId -eq 4242 -and $CommandText -eq $id }
        }

        It 'does not stop anything for an orphaned, unclaimed, paused or finished job' {
            Mock -ModuleName DlScripts Stop-DlProcessTree { }
            $orphan = & $script:Make 'running' 4242
            Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
            $unclaimed = & $script:Make 'pending' 0
            $paused = & $script:Make 'paused' 0
            $failed = & $script:Make 'failed' 4242
            foreach ($id in $orphan, $unclaimed, $paused, $failed) {
                InModuleScope DlScripts -Parameters @{ Id = $id } { Stop-DlJobWorker -Job (Get-DlJob -Id $Id) }
            }
            Should -Invoke -ModuleName DlScripts Stop-DlProcessTree -Times 0 -Exactly
        }

        It 'pauses: checks, stops the worker, re-reads its newest save, then stores the job as paused' {
            Mock -ModuleName DlScripts Stop-DlProcessTree {
                InModuleScope DlScripts -Parameters @{ Id = $CommandText } {
                    [void]$script:ControlLog.Add('stop')
                    $dying = Get-DlJobRecord -Id $Id
                    $dying.progress.done = 77
                    Save-DlJob -Job $dying
                }
            }
            $id = & $script:Make 'running' 4242
            $job = InModuleScope DlScripts -Parameters @{ Id = $id } { Suspend-DlJob -Id $Id }
            $stored = & $script:Record $id
            $stored.status | Should -Be 'paused'
            $stored.pid | Should -Be 0
            $stored.message | Should -Be 'Paused'
            $stored.progress.speedBps | Should -Be 0
            $stored.progress.etaSec | Should -BeNullOrEmpty
            $stored.progress.done | Should -Be 77
            $job.status | Should -Be 'paused'
            InModuleScope DlScripts { $script:ControlLog -join ',' } | Should -Be 'check,stop,pause'
        }

        It 'returns a job its worker just completed as it is, without pausing it' {
            Mock -ModuleName DlScripts Stop-DlProcessTree {
                InModuleScope DlScripts -Parameters @{ Id = $CommandText } { Complete-DlJob -Job (Get-DlJobRecord -Id $Id) -Status completed -Message 'all done' }
            }
            $id = & $script:Make 'running' 4242
            $job =InModuleScope DlScripts -Parameters @{ Id = $id } { Suspend-DlJob -Id $Id }
            $job.status | Should -Be 'completed'
            (& $script:Record $id).status | Should -Be 'completed'
            InModuleScope DlScripts { $script:ControlLog -join ',' } | Should -Be 'check'
        }

        It 'stops and changes nothing when the tool refuses the pause' {
            Mock -ModuleName DlScripts Stop-DlProcessTree { }
            $id = & $script:Make 'running' 4242 'refuse'
            { InModuleScope DlScripts -Parameters @{ Id = $id } { Suspend-DlJob -Id $Id } } | Should -Throw 'not now'
            Should -Invoke -ModuleName DlScripts Stop-DlProcessTree -Times 0 -Exactly
            (& $script:Record $id).status | Should -Be 'running'
        }

        It 'does not write the job when the worker could not be stopped' {
            Mock -ModuleName DlScripts Stop-DlProcessTree { throw 'not the worker' }
            $id = & $script:Make 'running' 4242
            { InModuleScope DlScripts -Parameters @{ Id = $id } { Suspend-DlJob -Id $Id } } | Should -Throw 'not the worker'
            (& $script:Record $id).status | Should -Be 'running'
            (& $script:Record $id).pid | Should -Be 4242
        }

        It 'resumes a paused, failed or orphaned job by setting it pending and starting a worker' -TestCases @(
            @{ Status = 'paused'; WorkerPid = 0 }
            @{ Status = 'failed'; WorkerPid = 4242 }
        ) {
            $id = & $script:Make $Status $WorkerPid
            $started = InModuleScope DlScripts -Parameters @{ Id = $id } { Resume-DlJob -Id $Id }
            $started | Should -BeTrue
            $stored = & $script:Record $id
            $stored.status | Should -Be 'pending'
            $stored.pid | Should -Be 0
            $stored.message | Should -BeNullOrEmpty
            $stored.completedAt | Should -BeNullOrEmpty
            Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly -ParameterFilter { $Name -eq $id }
        }

        It 'resumes a running job whose worker is dead' {
            Mock -ModuleName DlScripts Get-DlProcessStartTime { $null }
            $id = & $script:Make 'running' 4242
            (InModuleScope DlScripts -Parameters @{ Id = $id } { Resume-DlJob -Id $Id }) | Should -BeTrue
            Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 1 -Exactly -ParameterFilter { $Name -eq $id }
        }

        It 'starts nothing for a completed job or one with a live worker' {
            $done = & $script:Make 'completed' 0
            $alive = & $script:Make 'running' 4242
            foreach ($id in $done, $alive) {
                (InModuleScope DlScripts -Parameters @{ Id = $id } { Resume-DlJob -Id $Id }) | Should -BeFalse
            }
            Should -Invoke -ModuleName DlScripts Start-DlDetachedProcess -Times 0 -Exactly
            (& $script:Record $alive).status | Should -Be 'running'
        }

        It 'removes an unfinished job: checks, stops the worker, removes the pieces, then deletes record, log and temp file' {
            Mock -ModuleName DlScripts Stop-DlProcessTree { InModuleScope DlScripts { [void]$script:ControlLog.Add('stop') } }
            $id = & $script:Make 'running' 4242
            $folder = Join-Path (Join-Path $script:Root 'data') 'jobs'
            foreach ($name in "$id.log", "$id.json.tmp") { [System.IO.File]::WriteAllText((Join-Path $folder $name), 'x') }
            InModuleScope DlScripts -Parameters @{ Id = $id } { Remove-DlJob -Id $Id }
            @(Get-ChildItem -LiteralPath $folder -Filter "$id*").Count | Should -Be 0
            InModuleScope DlScripts { $script:ControlLog -join ',' } | Should -Be 'check,stop,remove'
        }

        It 'deletes nothing while the worker could not be stopped' {
            Mock -ModuleName DlScripts Stop-DlProcessTree { throw 'not the worker' }
            $id = & $script:Make 'running' 4242
            { InModuleScope DlScripts -Parameters @{ Id = $id } { Remove-DlJob -Id $Id } } | Should -Throw 'not the worker'
            (& $script:Record $id).status | Should -Be 'running'
            InModuleScope DlScripts { $script:ControlLog -join ',' } | Should -Be 'check'
        }

        It 'removes only the record of a completed job, without calling the tool' {
            Mock -ModuleName DlScripts Stop-DlProcessTree { }
            $id = & $script:Make 'completed' 0
            InModuleScope DlScripts -Parameters @{ Id = $id } { Remove-DlJob -Id $Id }
            Test-Path (Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$id.json") | Should -BeFalse
            InModuleScope DlScripts { $script:ControlLog.Count } | Should -Be 0
            Should -Invoke -ModuleName DlScripts Stop-DlProcessTree -Times 0 -Exactly
        }

        It 'keeps the pieces of a job its worker completed while it was being removed' {
            Mock -ModuleName DlScripts Stop-DlProcessTree {
                InModuleScope DlScripts -Parameters @{ Id = $CommandText } { Complete-DlJob -Job (Get-DlJobRecord -Id $Id) -Status completed -Message 'all done' }
            }
            $id = & $script:Make 'running' 4242
            InModuleScope DlScripts -Parameters @{ Id = $id } { Remove-DlJob -Id $Id }
            InModuleScope DlScripts { $script:ControlLog -join ',' } | Should -Be 'check'
            Test-Path (Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$id.json") | Should -BeFalse
        }

        It 'does not run a job that was paused before the worker claimed it' {
            $id = & $script:Make 'paused' 0
            InModuleScope DlScripts -Parameters @{ Id = $id } { Invoke-DlJobWorker -Id $Id | Out-Null }
            $stored = & $script:Record $id
            $stored.status | Should -Be 'paused'
            $stored.pid | Should -Be 0
            Test-Path (Join-Path (Join-Path (Join-Path $script:Root 'data') 'jobs') "$id.log") | Should -BeFalse
        }
    }
}
