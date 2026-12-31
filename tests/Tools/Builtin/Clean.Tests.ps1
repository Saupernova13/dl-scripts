BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Invoke-DlClean' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        # The real rom cleaner also lists the ROM library's staging folder: without this it would be this PC's.
        Set-DlTestConfig @{ destinations = @{ rom = (Join-Path $script:Root 'roms') } }
        # Stop before anything is cleaned if the ROM root ever resolves outside the test root.
        InModuleScope DlScripts { Get-RomRoot } | Should -BeLike "$($script:Root)*"
        $script:Data = $env:DL_DATA_HOME
        New-Item -ItemType Directory -Path $script:Data -Force | Out-Null
    }
    AfterEach {
        InModuleScope DlScripts { Set-DlLogOption -FilePath '' }
        Remove-DlTestRoot -Root $script:Root
    }

    It 'is registered as a visible command and the rom tool registers its cleaner' {
        $command = InModuleScope DlScripts { Get-DlCommand -Name 'clean' }
        $command.Function | Should -Be 'Invoke-DlClean'
        $command.Hidden | Should -BeFalse
        @(InModuleScope DlScripts { Get-DlCleanerList } | ForEach-Object { $_.Tool }) | Should -Contain 'rom'
    }

    It 'refuses a second cleaner of the same tool' {
        { InModuleScope DlScripts { Register-DlCleaner -Tool 'rom' -Function 'Get-RomCleanTarget' } } | Should -Throw '*already registered*'
    }

    It 'lists what the cleaners offer and removes nothing with --list' {
        $file = Join-Path $script:Data 'rom-debug.html'
        [System.IO.File]::WriteAllText($file, 'twelve bytes')
        $result = InModuleScope DlScripts { Invoke-DlClean -List }
        $result.status | Should -Be 'listed'
        @($result.items).Count | Should -Be 1
        $result.items[0].tool | Should -Be 'rom'
        $result.items[0].bytes | Should -Be 12
        $result.items[0].label | Should -Match 'saved debug page'
        $file | Should -Exist
    }

    It 'removes what the cleaners offer and says how much it freed' {
        $folder = Join-Path $script:Data 'rom-work/old'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'a.bin') -Value 'abc'
        $result = InModuleScope DlScripts { Invoke-DlClean }
        $result.status | Should -Be 'saved'
        $result.message | Should -Match 'Removed 1 item\(s\), freed 5 B'
        @($result.removed).Count | Should -Be 1
        $folder | Should -Not -Exist
    }

    It 'survives a failing cleaner: warns and still cleans the others' {
        [System.IO.File]::WriteAllText((Join-Path $script:Data 'rom-debug.html'), 'x')
        $log = Join-Path $script:Root 'dl.log'
        $result = InModuleScope DlScripts -Parameters @{ Log = $log } {
            param($Log)
            Set-DlLogOption -FilePath $Log
            function script:Get-BrokenCleanTarget { throw 'boom' }
            Register-DlCleaner -Tool 'broken' -Function 'Get-BrokenCleanTarget'
            Invoke-DlClean
        }
        @($result.removed).Count | Should -Be 1
        @(Get-Content -LiteralPath $log) -like '*`[WARN`]*The broken cleaner failed: boom' | Should -Not -BeNullOrEmpty
    }

    It 'removes finished job records and logs only with --all, never a running job' {
        $result = InModuleScope DlScripts {
            $done = New-DlJob -Tool 'manga' -Title 'Done' -Destination 'd' -Unit items -Total 1
            Complete-DlJob -Job $done -Status completed -Message 'ok'
            Set-Content -LiteralPath (Get-DlJobLogPath -Id $done.id) -Value 'log'
            $failed = New-DlJob -Tool 'tv' -Title 'Failed' -Destination 'd' -Unit items -Total 1
            Complete-DlJob -Job $failed -Status failed -Message 'no'
            $running = New-DlJob -Tool 'comics' -Title 'Running' -Destination 'd' -Unit items -Total 1
            $running.status = 'running'
            $running.pid = $PID
            Save-DlJob -Job $running
            $without = Invoke-DlClean -List
            $with = Invoke-DlClean -All
            [pscustomobject]@{ Without = $without; With = $with; Running = $running.id; Done = $done.id }
        }
        $result.Without.message | Should -Be 'Nothing to clean.'
        $result.With.status | Should -Be 'saved'
        @($result.With.removed).Count | Should -Be 3
        InModuleScope DlScripts -Parameters @{ Running = $result.Running; Done = $result.Done } {
            param($Running, $Done)
            (Get-DlJobPath -Id $Running) | Should -Exist
            (Get-DlJobPath -Id $Done) | Should -Not -Exist
        }
    }

    It 'never lists a paused job, however old, even with --all' {
        $paused = InModuleScope DlScripts {
            $job = New-DlJob -Tool 'tv' -Title 'Paused' -Destination 'd' -Unit items -Total 1
            $job.status = 'paused'
            Save-DlJob -Job $job
            $result = Invoke-DlClean -All
            [pscustomobject]@{ Result = $result; Id = $job.id }
        }
        $paused.Result.message | Should -Be 'Nothing to clean.'
        InModuleScope DlScripts -Parameters @{ Id = $paused.Id } { (Get-DlJobPath -Id $Id) | Should -Exist }
    }
}
