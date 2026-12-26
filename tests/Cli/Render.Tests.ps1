BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Format-DlResult' {
    It 'renders saved with one indented line per path' {
        $lines = InModuleScope DlScripts {
            Format-DlResult -Result (New-DlResult -Tool 't' -Status saved -Title 'Saga #1' -Data @{ paths = @('D:\a.cbz', 'D:\b.cbz') })
        }
        $lines | Should -Be @('Saved: Saga #1', '  D:\a.cbz', '  D:\b.cbz')
    }

    It 'renders saved with its message when there are no paths' {
        $lines = InModuleScope DlScripts {
            Format-DlResult -Result (New-DlResult -Tool 't' -Status saved -Title 'Telegram login' -Message 'Code sent.' -Data @{ loggedIn = $false })
        }
        $lines | Should -Be @('Saved: Telegram login', '  Code sent.')
    }

    It 'renders queued with the destination' {
        $lines = InModuleScope DlScripts {
            Format-DlResult -Result (New-DlResult -Tool 't' -Status queued -Title 'Dune' -Data @{ destination = 'D:\Movies'; torrent = 'x' })
        }
        $lines | Should -Be @('Queued in qBittorrent: Dune', '  Destination: D:\Movies')
    }

    It 'renders started with the job id and how to check it' {
        $lines = InModuleScope DlScripts {
            Format-DlResult -Result (New-DlResult -Tool 't' -Status started -Title 'Show' -Data @{ jobId = 'abc123abc123'; destination = 'D:\TV' })
        }
        $lines | Should -Be @('Started job abc123abc123: Show', '  Destination: D:\TV', '  Check: dl status abc123abc123')
    }

    It 'renders listed as one label per item, falling back to the item itself' {
        $lines = InModuleScope DlScripts {
            $items = @([pscustomobject]@{ label = 'first one' }, 'plain')
            Format-DlResult -Result (New-DlResult -Tool 't' -Status listed -Title 'x' -Data @{ items = $items })
        }
        $lines | Should -Be @('first one', 'plain')
    }

    It 'renders listed with no items as its message, and appends a log tail' {
        InModuleScope DlScripts {
            Format-DlResult -Result (New-DlResult -Tool 't' -Status listed -Title 'x' -Message 'No jobs.' -Data @{ items = @() })
        } | Should -Be @('No jobs.')
        InModuleScope DlScripts {
            Format-DlResult -Result (New-DlResult -Tool 't' -Status listed -Title 'x' -Data @{ items = @([pscustomobject]@{ label = 'job' }); logTail = @('l1', 'l2') })
        } | Should -Be @('job', '', '--- log ---', 'l1', 'l2')
    }

    It 'renders upToDate, notFound, failed, paused and removed as one line plus the message' -TestCases @(
        @{ Status = 'upToDate'; Label = 'Up to date' }
        @{ Status = 'notFound'; Label = 'Not found' }
        @{ Status = 'failed'; Label = 'Failed' }
        @{ Status = 'paused'; Label = 'Paused' }
        @{ Status = 'removed'; Label = 'Removed' }
    ) {
        $lines = InModuleScope DlScripts -Parameters @{ Status = $Status } {
            Format-DlResult -Result (New-DlResult -Tool 't' -Status $Status -Title 'Thing' -Message 'because')
        }
        $lines | Should -Be @("${Label}: Thing", '  because')
    }

    It 'omits the message line when there is no message' {
        (InModuleScope DlScripts { Format-DlResult -Result (New-DlResult -Tool 't' -Status upToDate -Title 'Thing') }) | Should -Be @('Up to date: Thing')
    }
}

Describe 'ConvertTo-DlJson' {
    It 'is ASCII only, escaping every character above 0x7F, and round-trips' {
        $title = "caf$([char]0xE9) $([char]0x65E5)$([char]0x672C) $([char]::ConvertFromUtf32(0x1F600))"
        $json = InModuleScope DlScripts -Parameters @{ Title = $title } {
            ConvertTo-DlJson -Result (New-DlResult -Tool 't' -Status saved -Title $Title -Data @{ paths = @('a') })
        }
        $json | Should -Match '^[\x00-\x7F]*$'
        $json | Should -Match '\\u00e9'
        $json | Should -Match '\\u65e5\\u672c'
        $json | Should -Match '\\ud83d\\ude00'
        ($json | ConvertFrom-Json).title | Should -Be $title
    }

    It 'keeps the status fields and nested data' {
        $parsed = InModuleScope DlScripts {
            ConvertTo-DlJson -Result (New-DlResult -Tool 'jobs' -Status listed -Title 'Jobs' -Message 'm' -Data @{ items = @([pscustomobject]@{ a = [pscustomobject]@{ b = 1 } }) })
        } | ConvertFrom-Json
        $parsed.tool | Should -Be 'jobs'
        $parsed.status | Should -Be 'listed'
        $parsed.items[0].a.b | Should -Be 1
    }

    It 'is a single line' {
        $json = InModuleScope DlScripts {
            ConvertTo-DlJson -Result (New-DlResult -Tool 't' -Status listed -Title 'x' -Data @{ items = @([pscustomobject]@{ a = 1 }, [pscustomobject]@{ a = 2 }) })
        }
        $json | Should -Not -Match "[\r\n]"
        $json | Should -Match '^\{.*\}$'
    }

    It 'prints an empty list as []' {
        (InModuleScope DlScripts { ConvertTo-DlJson -Result (New-DlResult -Tool 't' -Status listed -Title 'x' -Data @{ items = @() }) }) | Should -Match '"items":\[\]'
    }
}
