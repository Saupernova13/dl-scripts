BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Save-DlHttpFile' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Path = Join-Path $script:Root 'out/file.bin'
        $script:Payload = New-DlTestBytes -Length 600000
        $script:Handler = New-DlFakeHandler -Payload $script:Payload
        Mock -ModuleName DlScripts Wait-DlDelay { }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    BeforeAll {
        function Save-TestFile {
            param($Handler, $Path, [hashtable]$Extra = @{})
            InModuleScope DlScripts -Parameters @{ Handler = $Handler; Path = $Path; Extra = $Extra } {
                Save-DlHttpFile -Uri 'http://x/file.bin' -Path $Path -Session (New-DlHttpSession -Handler $Handler) @Extra
            }
        }
        function Test-SamePayload { param($Path, $Payload) [System.IO.File]::ReadAllBytes($Path).Length -eq $Payload.Length -and ([System.Linq.Enumerable]::SequenceEqual([byte[]][System.IO.File]::ReadAllBytes($Path), [byte[]]$Payload)) }
    }

    It 'downloads a fresh file and leaves no .part behind' {
        $result = Save-TestFile -Handler $script:Handler -Path $script:Path
        $result.Path | Should -Be $script:Path
        $result.Bytes | Should -Be 600000
        $result.Resumed | Should -BeFalse
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
        Test-Path -LiteralPath "$($script:Path).part" | Should -BeFalse
        $script:Handler.GetRequests().Count | Should -Be 1
        $script:Handler.GetRequests()[0].Range | Should -BeNullOrEmpty
    }

    It 'resumes a .part with a Range request and appends on 206' {
        New-Item -ItemType Directory -Path (Split-Path $script:Path) | Out-Null
        [System.IO.File]::WriteAllBytes("$($script:Path).part", $script:Payload[0..99999])
        $result = Save-TestFile -Handler $script:Handler -Path $script:Path
        $result.Resumed | Should -BeTrue
        $script:Handler.GetRequests()[0].Range | Should -Be 'bytes=100000-'
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
    }

    It 'restarts from zero when the server answers a Range request with 200' {
        New-Item -ItemType Directory -Path (Split-Path $script:Path) | Out-Null
        [System.IO.File]::WriteAllBytes("$($script:Path).part", (New-Object byte[] 5000))
        $script:Handler.IgnoreRange = $true
        $result = Save-TestFile -Handler $script:Handler -Path $script:Path
        $result.Resumed | Should -BeFalse
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
    }

    It 'treats a 416 on a complete .part as done' {
        New-Item -ItemType Directory -Path (Split-Path $script:Path) | Out-Null
        [System.IO.File]::WriteAllBytes("$($script:Path).part", $script:Payload)
        $result = Save-TestFile -Handler $script:Handler -Path $script:Path
        $result.Resumed | Should -BeTrue
        $script:Handler.GetRequests().Count | Should -Be 1
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
        Test-Path -LiteralPath "$($script:Path).part" | Should -BeFalse
    }

    It 'discards a .part longer than the file and downloads again' {
        New-Item -ItemType Directory -Path (Split-Path $script:Path) | Out-Null
        [System.IO.File]::WriteAllBytes("$($script:Path).part", (New-Object byte[] 700000))
        $result = Save-TestFile -Handler $script:Handler -Path $script:Path
        $result.Bytes | Should -Be 600000
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
        $script:Handler.GetRequests().Count | Should -Be 2
    }

    It 'resumes after an IOException part-way through the body' {
        $script:Handler.FailAfterBytes = 300000
        $result = Save-TestFile -Handler $script:Handler -Path $script:Path
        $result.Resumed | Should -BeTrue
        $script:Handler.GetRequests().Count | Should -Be 2
        $script:Handler.GetRequests()[1].Range | Should -Be 'bytes=300000-'
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 1 -Exactly
    }

    It 'abandons a stalled read and resumes' {
        $script:Handler.StallAfterBytes = 100000
        $result = Save-TestFile -Handler $script:Handler -Path $script:Path -Extra @{ StallSec = 0.5 }
        $result.Resumed | Should -BeTrue
        $script:Handler.GetRequests()[1].Range | Should -Be 'bytes=100000-'
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
    }

    It 'fails when the body ends before the declared length and nothing more arrives' {
        $script:Handler.TruncateAfterBytes = 0
        $failure = try { Save-TestFile -Handler $script:Handler -Path $script:Path -Extra @{ MaxAttempts = 2 }; $null } catch { $_.Exception }
        $failure.Message | Should -BeLike 'Download ended at * of 600000 bytes.'
        Test-Path -LiteralPath $script:Path | Should -BeFalse
    }

    It 'keeps going through more interruptions than MaxAttempts while each one makes progress' {
        $cuts = @{ Left = 6 }
        $script:Handler.FailAfterBytes = 50000
        Mock -ModuleName DlScripts Wait-DlDelay {
            $cuts.Left--
            if ($cuts.Left -gt 0) { $script:Handler.FailAfterBytes = 50000 }
        }
        Save-TestFile -Handler $script:Handler -Path $script:Path | Out-Null
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 6 -Exactly
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
    }

    It 'fails after 5 consecutive interruptions that wrote nothing' {
        1..5 | ForEach-Object { $script:Handler.Enqueue((New-DlFakeResponse -Fault)) }
        $failure = try { Save-TestFile -Handler $script:Handler -Path $script:Path; $null } catch { $_.Exception }
        $failure.Message | Should -Be 'injected network failure'
        $script:Handler.GetRequests().Count | Should -Be 5
    }

    It 'skips a finished file of the right length, but not with -Force' {
        New-Item -ItemType Directory -Path (Split-Path $script:Path) | Out-Null
        [System.IO.File]::WriteAllBytes($script:Path, $script:Payload)
        $skipped = Save-TestFile -Handler $script:Handler -Path $script:Path
        $skipped.Bytes | Should -Be 600000
        $skipped.Resumed | Should -BeFalse
        $script:Handler.GetRequests().Count | Should -Be 1
        Save-TestFile -Handler $script:Handler -Path $script:Path -Extra @{ Force = $true } | Out-Null
        $script:Handler.GetRequests().Count | Should -Be 2
    }

    It 'replaces an existing file of the wrong length' {
        New-Item -ItemType Directory -Path (Split-Path $script:Path) | Out-Null
        [System.IO.File]::WriteAllBytes($script:Path, (New-Object byte[] 10))
        Save-TestFile -Handler $script:Handler -Path $script:Path | Out-Null
        Test-SamePayload $script:Path $script:Payload | Should -BeTrue
    }

    It 'reports progress ending at the full length' {
        $calls = New-Object System.Collections.Generic.List[object]
        $callback = { param($done, $total) $calls.Add(@($done, $total)) }
        Save-TestFile -Handler $script:Handler -Path $script:Path -Extra @{ OnProgress = $callback } | Out-Null
        $calls.Count | Should -BeGreaterThan 0
        $calls[$calls.Count - 1][0] | Should -Be 600000
        $calls[$calls.Count - 1][1] | Should -Be 600000
    }

    It 'does not retry a 404' {
        $missing = New-DlFakeHandler
        $missing.Enqueue((New-DlFakeResponse -Status 404))
        $failure = try { Save-TestFile -Handler $missing -Path $script:Path; $null } catch { $_.Exception }
        $failure.Data['StatusCode'] | Should -Be 404
        $missing.GetRequests().Count | Should -Be 1
    }
}
