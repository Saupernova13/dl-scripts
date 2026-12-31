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

    It 'posts raw bytes with their content type' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'ok'))
        InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } {
            Invoke-DlHttp -Uri 'http://x/up' -Method POST -BodyBytes ([System.Text.Encoding]::ASCII.GetBytes('abc')) -ContentType 'application/x-bittorrent' -Session (New-DlHttpSession -Handler $Handler)
        } | Out-Null
        $request = $script:Handler.GetRequests()[0]
        $request.Body | Should -Be 'abc'
        $request.ContentType | Should -Be 'application/x-bittorrent'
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

Describe 'the fake server routes' {
    AfterEach { Reset-DlFakeHttp }

    It 'matches the body, reuses the last response and falls back to the queue' {
        $handler = Use-DlFakeHttp
        $handler.AddRoute('^POST http://x/rpc\n.*"method":"a"', (New-DlFakeResponse -Json @{ n = 1 }))
        $handler.AddRoute('^POST http://x/rpc\n.*"method":"a"', (New-DlFakeResponse -Json @{ n = 2 }))
        $handler.Enqueue((New-DlFakeResponse -Json @{ n = 9 }))
        $got = InModuleScope DlScripts {
            foreach ($method in 'a', 'a', 'a', 'b') {
                (Invoke-DlHttp -Uri 'http://x/rpc' -Method POST -Body "{`"method`":`"$method`"}" -ContentType 'application/json' -As Json -Session (Get-DlHttpSession)).n
            }
        }
        $got | Should -Be @(1, 2, 2, 9)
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
