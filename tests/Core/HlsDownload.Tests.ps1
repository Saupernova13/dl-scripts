BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Save-Hls {
        param($Handler, [string]$Path, [string]$Uri = 'https://cdn.test/v/index.m3u8', [hashtable]$Extra = @{})
        InModuleScope DlScripts -Parameters @{ Handler = $Handler; Path = $Path; Uri = $Uri; Extra = $Extra } {
            Save-DlHlsStream -Uri $Uri -Path $Path -Session (New-DlHttpSession -Handler $Handler) @Extra
        }
    }
    function script:Measure-Stream {
        param($Handler, [string]$Uri)
        InModuleScope DlScripts -Parameters @{ Handler = $Handler; Uri = $Uri } { Get-DlStreamSize -Uri $Uri -Session (New-DlHttpSession -Handler $Handler) }
    }
    function script:Add-Response {
        param($Handler, [string]$Text, [byte[]]$Bytes, [int]$Status = 200)
        if ($Bytes) { $Handler.Enqueue((New-DlFakeResponse -Status $Status -Bytes $Bytes)) } else { $Handler.Enqueue((New-DlFakeResponse -Status $Status -Text $Text)) }
    }
}

Describe 'Save-DlHlsStream' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Path = Join-Path $script:Root 'out/Show S01E01.ts'
        $script:Handler = New-DlFakeHandler
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Wait-DlDelay { }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'joins clear segments in order, follows a master to its best variant and leaves no .part' {
        Add-Response $script:Handler -Text (Get-DlFixture -Area hls -Name 'master.m3u8' -Raw)
        Add-Response $script:Handler -Text (Get-DlFixture -Area hls -Name 'segments-clear.m3u8' -Raw)
        Add-Response $script:Handler -Bytes ([byte[]](1, 2, 3))
        Add-Response $script:Handler -Bytes ([byte[]](4, 5))
        Add-Response $script:Handler -Bytes ([byte[]](6))
        $result = Save-Hls $script:Handler $script:Path
        $result.Bytes | Should -Be 6
        [System.IO.File]::ReadAllBytes($script:Path) | Should -Be ([byte[]](1, 2, 3, 4, 5, 6))
        Test-Path -LiteralPath "$($script:Path).part" | Should -BeFalse
        $uris = @($script:Handler.GetRequests() | ForEach-Object { $_.Uri })
        $uris[0] | Should -Be 'https://cdn.test/v/index.m3u8'
        $uris[1] | Should -Be 'https://cdn.test/hi/index.m3u8?t=1'
        $uris[2] | Should -Be 'https://cdn.test/hi/seg0.ts'
    }

    It 'decrypts AES-128 segments, fetching the key once' {
        $key = [byte[]](1..16)
        $encrypt = {
            param([string]$Text, [long]$Sequence)
            $iv = New-Object byte[] 16
            $iv[15] = [byte]$Sequence
            $aes = [System.Security.Cryptography.Aes]::Create()
            $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'; $aes.Key = $key; $aes.IV = $iv
            $data = [System.Text.Encoding]::ASCII.GetBytes($Text)
            , $aes.CreateEncryptor().TransformFinalBlock($data, 0, $data.Length)
        }
        Add-Response $script:Handler -Text (Get-DlFixture -Area hls -Name 'segments-encrypted.m3u8' -Raw)
        Add-Response $script:Handler -Bytes $key
        Add-Response $script:Handler -Bytes (& $encrypt 'first segment payload' 5)
        Add-Response $script:Handler -Bytes (& $encrypt 'second one' 6)
        Save-Hls $script:Handler $script:Path | Out-Null
        [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($script:Path)) | Should -Be 'first segment payloadsecond one'
        @($script:Handler.GetRequests() | Where-Object { $_.Uri -like '*key.bin' }).Count | Should -Be 1
    }

    It 'asks for each byte range of a playlist that is not whole files' {
        Add-Response $script:Handler -Text (Get-DlFixture -Area hls -Name 'ranges-gap.m3u8' -Raw)
        Add-Response $script:Handler -Bytes (New-DlTestBytes -Length 10) -Status 206
        Add-Response $script:Handler -Bytes (New-DlTestBytes -Length 10) -Status 206
        $result = Save-Hls $script:Handler $script:Path
        $result.Bytes | Should -Be 20
        $ranges = @($script:Handler.GetRequests() | Where-Object { $_.Range } | ForEach-Object { $_.Range })
        $ranges | Should -Be @('bytes=0-9', 'bytes=20-29')
    }

    It 'downloads a single-file byte-range playlist whole, reporting progress, and resumes its .part' {
        $payload = New-DlTestBytes -Length 3523120
        Add-Response $script:Handler -Text (Get-DlFixture -Area hls -Name 'ranges-single.m3u8' -Raw)
        New-Item -ItemType Directory -Path (Split-Path $script:Path) | Out-Null
        [System.IO.File]::WriteAllBytes("$($script:Path).part", $payload[0..99999])
        $script:Handler.Payload = $payload
        $script:Seen = @{ Done = 0; Total = 0 }
        $result = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler; Path = $script:Path; Seen = $script:Seen } {
            Save-DlHlsStream -Uri 'https://cdn.test/v/index.m3u8' -Path $Path -Session (New-DlHttpSession -Handler $Handler) -OnProgress { param($d, $t) $Seen.Done = $d; $Seen.Total = $t }
        }
        $result.Bytes | Should -Be 3523120
        $script:Seen.Done | Should -Be 3523120
        $script:Seen.Total | Should -Be 3523120
        $script:Handler.GetRequests()[1].Range | Should -Be 'bytes=100000-'
        [System.IO.File]::ReadAllBytes($script:Path).Length | Should -Be 3523120
    }

    It 'downloads two whole files, joins them in order and skips a finished one on a rerun' {
        $first = New-DlTestBytes -Length 300
        $second = New-DlTestBytes -Length 120
        Add-Response $script:Handler -Text (Get-DlFixture -Area hls -Name 'ranges-two-files.m3u8' -Raw)
        Add-Response $script:Handler -Bytes $first
        Add-Response $script:Handler -Bytes $second
        Save-Hls $script:Handler $script:Path | Out-Null
        [System.IO.File]::ReadAllBytes($script:Path) | Should -Be ([byte[]]($first + $second))
        @(Get-ChildItem -LiteralPath (Split-Path $script:Path)).Count | Should -Be 1

        # An interrupted run left piece 0 finished and piece 1 absent.
        Remove-Item -LiteralPath $script:Path
        [System.IO.File]::WriteAllBytes("$($script:Path).piece0", $first)
        $again = New-DlFakeHandler
        Add-Response $again -Text (Get-DlFixture -Area hls -Name 'ranges-two-files.m3u8' -Raw)
        Add-Response $again -Bytes $first
        Add-Response $again -Bytes $second
        Save-Hls $again $script:Path | Out-Null
        [System.IO.File]::ReadAllBytes($script:Path) | Should -Be ([byte[]]($first + $second))
    }

    It 'aborts past the cap and leaves no partial output' {
        Add-Response $script:Handler -Text (Get-DlFixture -Area hls -Name 'segments-clear.m3u8' -Raw)
        Add-Response $script:Handler -Bytes (New-DlTestBytes -Length 100)
        { Save-Hls $script:Handler $script:Path -Extra @{ MaxBytes = 50 } } | Should -Throw '*cap*'
        @(Get-ChildItem -LiteralPath (Split-Path $script:Path)).Count | Should -Be 0
    }

    It 'removes the .part when a segment fails' {
        Add-Response $script:Handler -Text (Get-DlFixture -Area hls -Name 'segments-clear.m3u8' -Raw)
        Add-Response $script:Handler -Bytes (New-DlTestBytes -Length 10)
        Add-Response $script:Handler -Text 'gone' -Status 404
        { Save-Hls $script:Handler $script:Path } | Should -Throw '*404*'
        @(Get-ChildItem -LiteralPath (Split-Path $script:Path)).Count | Should -Be 0
    }

    It 'rejects a playlist without segments' {
        Add-Response $script:Handler -Text "#EXTM3U`n#EXT-X-ENDLIST`n"
        { Save-Hls $script:Handler $script:Path } | Should -Throw '*no segments*'
    }
}

Describe 'Get-DlStreamSize' {
    BeforeEach { InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true } }

    It 'sums the whole files of a byte-range playlist' {
        $handler = New-DlFakeHandler
        Add-Response $handler -Text (Get-DlFixture -Area hls -Name 'ranges-two-files.m3u8' -Raw)
        Measure-Stream $handler 'https://cdn.test/v/index.m3u8' | Should -Be 420
    }

    It 'cannot tell the size of a segmented stream' {
        $handler = New-DlFakeHandler
        Add-Response $handler -Text (Get-DlFixture -Area hls -Name 'segments-clear.m3u8' -Raw)
        Measure-Stream $handler 'https://cdn.test/v/index.m3u8' | Should -BeNullOrEmpty
    }

    It 'measures a direct file with a HEAD' {
        $handler = New-DlFakeHandler -Payload (New-DlTestBytes -Length 5000)
        Measure-Stream $handler 'https://cdn.test/a.mp4' | Should -Be 5000
        $handler.GetRequests()[0].Method | Should -Be 'HEAD'
    }

    It 'falls back to a one-byte Range request when HEAD is refused' {
        $handler = New-DlFakeHandler -Payload (New-DlTestBytes -Length 5000)
        Add-Response $handler -Text '' -Status 405
        Measure-Stream $handler 'https://cdn.test/a.mp4' | Should -Be 5000
        $handler.GetRequests()[1].Range | Should -Be 'bytes=0-0'
    }

    It 'returns null when nothing says' {
        $handler = New-DlFakeHandler
        Add-Response $handler -Text '' -Status 404
        Add-Response $handler -Text '' -Status 404
        Measure-Stream $handler 'https://cdn.test/a.mp4' | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-DlMp4' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Ts = Join-Path $script:Root 'Show S01E01.ts'
        [System.IO.File]::WriteAllBytes($script:Ts, [byte[]](1, 2, 3))
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        # ffmpeg is looked up in an empty PATH and then in this folder, never on this PC.
        $script:Bin = Join-Path $script:Root 'bin'
        New-Item -ItemType Directory -Path $script:Bin | Out-Null
        $script:SavedPath = $env:PATH
        $env:PATH = $script:Bin
        Mock -ModuleName DlScripts Get-DlKnownToolDirectory { $script:Bin }
    }
    AfterEach {
        $env:PATH = $script:SavedPath
        Remove-DlTestRoot -Root $script:Root
    }

    It 'keeps the .ts when ffmpeg is not found' {
        InModuleScope DlScripts -Parameters @{ Ts = $script:Ts } { ConvertTo-DlMp4 -Path $Ts } | Should -Be $script:Ts
        Test-Path -LiteralPath $script:Ts | Should -BeTrue
    }

    It 'remuxes to .mp4 and removes the .ts' {
        New-Item -ItemType File -Path (Join-Path $script:Bin 'ffmpeg'), (Join-Path $script:Bin 'ffmpeg.exe') | Out-Null
        Mock -ModuleName DlScripts Invoke-DlNativeTool { [System.IO.File]::WriteAllBytes($ArgumentList[-1], [byte[]](9, 9)); [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
        $mp4 = InModuleScope DlScripts -Parameters @{ Ts = $script:Ts } { ConvertTo-DlMp4 -Path $Ts }
        $mp4 | Should -Be (Join-Path $script:Root 'Show S01E01.mp4')
        Test-Path -LiteralPath $mp4 | Should -BeTrue
        Test-Path -LiteralPath $script:Ts | Should -BeFalse
        Test-Path -LiteralPath "$mp4.part" | Should -BeFalse
    }

    It 'keeps the .ts when ffmpeg fails' {
        New-Item -ItemType File -Path (Join-Path $script:Bin 'ffmpeg'), (Join-Path $script:Bin 'ffmpeg.exe') | Out-Null
        Mock -ModuleName DlScripts Invoke-DlNativeTool { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'boom' } }
        InModuleScope DlScripts -Parameters @{ Ts = $script:Ts } { ConvertTo-DlMp4 -Path $Ts } | Should -Be $script:Ts
        Test-Path -LiteralPath $script:Ts | Should -BeTrue
    }
}
