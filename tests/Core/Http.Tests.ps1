BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Invoke-DlHttp' {
    BeforeEach {
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Handler = New-DlFakeHandler
    }

    It 'decodes text as UTF-8 whatever the Content-Type says' {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes("caf$([char]0xE9) $([char]0x65E5)")
        $script:Handler.Enqueue((New-DlFakeResponse -Bytes $bytes -ContentType 'image/png'))
        $text = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Invoke-DlHttp -Uri 'http://x/a' -Session (New-DlHttpSession -Handler $Handler)
        }
        $text | Should -Be "caf$([char]0xE9) $([char]0x65E5)"
    }

    It 'strips a byte order mark and parses JSON' {
        $bytes = [byte[]](0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::UTF8.GetBytes('{"name":"x","n":[1,2]}')
        $script:Handler.Enqueue((New-DlFakeResponse -Bytes $bytes))
        $json = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Invoke-DlHttp -Uri 'http://x/a' -As Json -Session (New-DlHttpSession -Handler $Handler)
        }
        $json.name | Should -Be 'x'
        $json.n | Should -Be @(1, 2)
    }

    It 'returns bytes untouched' {
        $script:Handler.Enqueue((New-DlFakeResponse -Bytes ([byte[]](0, 255, 128))))
        $bytes = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            , (Invoke-DlHttp -Uri 'http://x/a' -As Bytes -Session (New-DlHttpSession -Handler $Handler))
        }
        , $bytes | Should -BeOfType ([byte[]])
        $bytes | Should -Be @(0, 255, 128)
    }

    It 'posts a form url-encoded' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'ok'))
        InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Invoke-DlHttp -Uri 'http://x/login' -Method POST -Form @{ user = 'a b'; q = 'x&y' } -Session (New-DlHttpSession -Handler $Handler)
        } | Out-Null
        $request = $script:Handler.GetRequests()[0]
        $request.Method | Should -Be 'POST'
        $request.Body | Should -Match 'user=a%20b'
        $request.Body | Should -Match 'q=x%26y'
        $request.ContentType | Should -Match 'application/x-www-form-urlencoded'
    }

    It 'posts a raw body with its content type' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'ok'))
        InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Invoke-DlHttp -Uri 'http://x/api' -Method POST -Body '{"a":1}' -ContentType 'application/json' -Session (New-DlHttpSession -Handler $Handler)
        } | Out-Null
        $request = $script:Handler.GetRequests()[0]
        $request.Body | Should -Be '{"a":1}'
        $request.ContentType | Should -Match 'application/json'
    }

    It 'throws a typed error with the status for a 404 and does not retry' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 404))
        $failure = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            try { Invoke-DlHttp -Uri 'http://x/missing' -Session (New-DlHttpSession -Handler $Handler); $null } catch { $_.Exception }
        }
        $failure | Should -BeOfType ([System.Net.Http.HttpRequestException])
        $failure.Message | Should -Be 'GET http://x/missing returned 404 Not Found'
        $failure.Data['StatusCode'] | Should -Be 404
        $script:Handler.GetRequests().Count | Should -Be 1
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 0 -Exactly
    }

    It 'retries a 503 with exponential backoff and then succeeds' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 503))
        $script:Handler.Enqueue((New-DlFakeResponse -Status 500))
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'finally'))
        $text = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Invoke-DlHttp -Uri 'http://x/a' -Session (New-DlHttpSession -Handler $Handler)
        }
        $text | Should -Be 'finally'
        $script:Handler.GetRequests().Count | Should -Be 3
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -ParameterFilter { $Seconds -eq 1 } -Times 1 -Exactly
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -ParameterFilter { $Seconds -eq 2 } -Times 1 -Exactly
    }

    It 'gives up after MaxAttempts and throws the last status error' {
        1..3 | ForEach-Object { $script:Handler.Enqueue((New-DlFakeResponse -Status 502)) }
        $failure = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            try { Invoke-DlHttp -Uri 'http://x/a' -Session (New-DlHttpSession -Handler $Handler); $null } catch { $_.Exception }
        }
        $failure.Data['StatusCode'] | Should -Be 502
        $script:Handler.GetRequests().Count | Should -Be 3
    }

    It 'honours Retry-After and caps it at 60 seconds' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 429 -RetryAfterSeconds 5))
        $script:Handler.Enqueue((New-DlFakeResponse -Status 503 -RetryAfterSeconds 500))
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'ok'))
        InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Invoke-DlHttp -Uri 'http://x/a' -Session (New-DlHttpSession -Handler $Handler)
        } | Out-Null
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -ParameterFilter { $Seconds -eq 5 } -Times 1 -Exactly
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -ParameterFilter { $Seconds -eq 60 } -Times 1 -Exactly
    }

    It 'caps the exponential backoff at 30 seconds' {
        $delays = InModuleScope DlScripts {
            $failure = New-Object System.IO.IOException('x')
            1..8 | ForEach-Object { Get-DlRetryDelay -Exception $failure -Attempt $_ }
        }
        $delays | Should -Be @(1, 2, 4, 8, 16, 30, 30, 30)
    }

    It 'retries a network error' {
        $script:Handler.Enqueue((New-DlFakeResponse -Fault))
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'back'))
        $text = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Invoke-DlHttp -Uri 'http://x/a' -Session (New-DlHttpSession -Handler $Handler)
        }
        $text | Should -Be 'back'
        Should -Invoke -ModuleName DlScripts Wait-DlDelay -Times 1 -Exactly
    }

    It 'turns a timeout into a TimeoutException naming the request' {
        $script:Handler.Enqueue((New-DlFakeResponse -Hang))
        $failure = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            try { Invoke-DlHttp -Uri 'http://x/slow' -TimeoutSec 0.2 -MaxAttempts 1 -Session (New-DlHttpSession -Handler $Handler); $null } catch { $_.Exception }
        }
        $failure | Should -BeOfType ([System.TimeoutException])
        $failure.Message | Should -BeLike 'GET http://x/slow timed out*'
    }
}

Describe 'Resolve-DlRedirect' {
    BeforeEach { $script:Handler = New-DlFakeHandler }

    It 'returns the absolute Location of a relative redirect' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 302 -Location '/next/page'))
        $target = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Resolve-DlRedirect -Uri 'http://host.test/start' -Session (New-DlHttpSession -Handler $Handler -NoRedirect)
        }
        $target | Should -Be 'http://host.test/next/page'
    }

    It 'returns an absolute Location as is' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 301 -Location 'https://other.test/x'))
        $target = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Resolve-DlRedirect -Uri 'http://host.test/start' -Session (New-DlHttpSession -Handler $Handler)
        }
        $target | Should -Be 'https://other.test/x'
    }

    It 'returns $null when the URL does not redirect' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 200 -Text 'page'))
        $target = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Resolve-DlRedirect -Uri 'http://host.test/start' -Session (New-DlHttpSession -Handler $Handler)
        }
        $target | Should -BeNullOrEmpty
    }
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

    It 'fails when the body keeps ending before the declared length' {
        $script:Handler.TruncateAfterBytes = 100
        $failure = try { Save-TestFile -Handler $script:Handler -Path $script:Path -Extra @{ MaxAttempts = 2 }; $null } catch { $_.Exception }
        $failure.Message | Should -BeLike 'Download ended at * of 600000 bytes.'
        Test-Path -LiteralPath $script:Path | Should -BeFalse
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
