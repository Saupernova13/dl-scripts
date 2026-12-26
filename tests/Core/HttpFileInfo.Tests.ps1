BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Info {
        param([string]$Uri = 'http://x/files/a.bin', [hashtable]$Response = @{})
        $handler = New-DlFakeHandler
        $handler.Enqueue((New-DlFakeResponse @Response))
        InModuleScope DlScripts -Parameters @{ Handler = $handler; Uri = $Uri } {
            Get-DlRemoteFile -Uri $Uri -Session (New-DlHttpSession -Handler $Handler)
        }
    }
}

Describe 'Get-DlRemoteFile' {
    It 'reads a quoted name, the length and the type' {
        $info = Get-Info -Response @{ Text = 'twelve bytes'; ContentType = 'application/zip'; ContentDisposition = 'attachment; filename="My File.zip"' }
        $info.Name | Should -Be 'My File.zip'
        $info.Length | Should -Be 12
        $info.ContentType | Should -Be 'application/zip'
        $info.IsAttachment | Should -BeTrue
    }

    It 'reads an unquoted name with spaces that .NET cannot parse' {
        (Get-Info -Response @{ ContentDisposition = 'attachment; filename=My File.zip' }).Name | Should -Be 'My File.zip'
    }

    It 'prefers filename* and decodes it' {
        $info = Get-Info -Response @{ ContentDisposition = "attachment; filename=`"plain.txt`"; filename*=UTF-8''caf%C3%A9%20menu.pdf" }
        $info.Name | Should -Be "caf$([char]0xE9) menu.pdf"
    }

    It 'keeps only the leaf of a name that holds a path' {
        (Get-Info -Response @{ ContentDisposition = 'inline; filename="..\..\evil/dir\real.zip"' }).Name | Should -Be 'real.zip'
        (Get-Info -Response @{ ContentDisposition = 'inline; filename="x.zip"' }).IsAttachment | Should -BeFalse
    }

    It 'takes the name from the address, decoded, without the query' {
        $info = Get-Info -Uri 'http://x/dl/My%20Tool%20v2.exe?token=abc&n=1' -Response @{ ContentType = 'application/octet-stream' }
        $info.Name | Should -Be 'My Tool v2.exe'
        (Get-Info -Uri 'http://x/').Name | Should -Be ''
    }

    It 'throws on a failing status' {
        { Get-Info -Response @{ Status = 404 } } | Should -Throw '*404*'
    }
}
