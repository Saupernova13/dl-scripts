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
}
