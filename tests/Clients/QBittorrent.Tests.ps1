BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Add-Torrent {
        param([hashtable]$Arguments = @{})
        $Arguments.BaseUrl = 'http://localhost:8080/'
        if (-not $Arguments.ContainsKey('Uri')) { $Arguments.Uri = 'magnet:?xt=urn:btih:abc&dn=x y' }
        if (-not $Arguments.ContainsKey('SavePath')) { $Arguments.SavePath = 'D:\Manga\Manhwa\Solo Leveling' }
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Add-QBittorrentTorrent @Arguments }
    }
}

Describe 'Add-QBittorrentTorrent' {
    BeforeEach {
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Handler = New-DlFakeHandler
        $script:Session = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } { New-DlHttpSession -Handler $Handler }
        Mock -ModuleName DlScripts Get-DlHttpSession { $script:Session }
    }

    It 'posts urls and savepath as a form to the add endpoint' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'Ok.'))
        Add-Torrent
        $request = $script:Handler.GetRequests()[0]
        $request.Method | Should -Be 'POST'
        $request.Uri | Should -Be 'http://localhost:8080/api/v2/torrents/add'
        $request.ContentType | Should -Match 'application/x-www-form-urlencoded'
        $request.Body | Should -Match 'urls=magnet%3A%3Fxt%3Durn%3Abtih%3Aabc%26dn%3Dx%20y'
        $request.Body | Should -Match 'savepath=D%3A%5CManga%5CManhwa%5CSolo%20Leveling'
        $request.Body | Should -Not -Match 'category|tags'
    }

    It 'sends the category and tags when given' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'Ok.'))
        Add-Torrent @{ Category = 'manga'; Tags = 'dl,volumes' }
        $body = $script:Handler.GetRequests()[0].Body
        $body | Should -Match 'category=manga'
        $body | Should -Match 'tags=dl%2Cvolumes'
    }

    It 'sends the content layout only when given' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'Ok.'))
        Add-Torrent @{ ContentLayout = 'NoSubfolder' }
        $script:Handler.GetRequests()[0].Body | Should -Match 'contentLayout=NoSubfolder'
    }

    It 'uploads torrent bytes as a multipart file part with the same fields' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'Ok.'))
        $bytes = [System.Text.Encoding]::ASCII.GetBytes('d4:infoe')
        InModuleScope DlScripts -Parameters @{ Bytes = $bytes } {
            Add-QBittorrentTorrent -BaseUrl 'http://localhost:8080/' -TorrentBytes $Bytes -TorrentName 'game.torrent' -SavePath 'D:\Games' -ContentLayout NoSubfolder -Category games
        }
        $request = $script:Handler.GetRequests()[0]
        $request.Uri | Should -Be 'http://localhost:8080/api/v2/torrents/add'
        $request.ContentType | Should -Match '^multipart/form-data; boundary=dl'
        $request.Body | Should -Match 'name="torrents"; filename="game.torrent"'
        $request.Body | Should -Match 'Content-Type: application/x-bittorrent\r\n\r\nd4:infoe\r\n'
        $request.Body | Should -Match 'name="savepath"\r\n\r\nD:\\Games\r\n'
        $request.Body | Should -Match 'name="contentLayout"\r\n\r\nNoSubfolder\r\n'
        $request.Body | Should -Match 'name="category"\r\n\r\ngames\r\n'
        $request.Body | Should -Not -Match 'name="urls"'
    }

    It 'treats a 200 with the body Fails. as a rejected torrent' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'Fails.'))
        { Add-Torrent } | Should -Throw "*rejected the torrent*"
    }

    It 'explains how to bypass the login when qBittorrent answers 403, without retrying' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 403 -Text 'Forbidden'))
        { Add-Torrent } | Should -Throw '*Bypass authentication for clients on localhost*'
        $script:Handler.GetRequests().Count | Should -Be 1
    }

    It 'lets other failures through' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 404 -Text 'nope'))
        { Add-Torrent } | Should -Throw '*404*'
    }
}

Describe 'qBittorrent session and torrent control' {
    BeforeEach {
        Mock -ModuleName DlScripts Wait-DlDelay { }
        $script:Handler = New-DlFakeHandler
        $script:Session = InModuleScope DlScripts -Parameters @{ Handler = $script:Handler } { New-DlHttpSession -Handler $Handler }
        Mock -ModuleName DlScripts Get-DlHttpSession { $script:Session }
    }

    It 'logs in with the user name and password as a form and keeps the session' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'Ok.'))
        $session = InModuleScope DlScripts -Parameters @{ S = $script:Session } { Connect-QBittorrent -BaseUrl 'http://localhost:8080/' -UserName 'me' -Password 'p w' -Session $S }
        $session | Should -Not -BeNullOrEmpty
        $request = $script:Handler.GetRequests()[0]
        $request.Uri | Should -Be 'http://localhost:8080/api/v2/auth/login'
        $request.Body | Should -Match 'username=me'
        $request.Body | Should -Match 'password=p%20w'
    }

    It 'throws, without echoing the password, when the login is refused' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'Fails.'))
        { InModuleScope DlScripts -Parameters @{ S = $script:Session } { Connect-QBittorrent -BaseUrl 'http://localhost:8080' -UserName 'me' -Password 'secretpw' -Session $S } } | Should -Throw "*refused the login for 'me'*"
    }

    It 'reports running only when the version call answers' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'v5.1.2'))
        InModuleScope DlScripts { Test-QBittorrentRunning -BaseUrl 'http://localhost:8080' } | Should -BeTrue
        $script:Handler.Enqueue((New-DlFakeResponse -Status 403 -Text 'Forbidden'))
        InModuleScope DlScripts { Test-QBittorrentRunning -BaseUrl 'http://localhost:8080' } | Should -BeFalse
    }

    It 'lists torrents by hash and by tag, empty when none' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text '[{"hash":"abc","state":"pausedDL","progress":0.5}]'))
        $found = @(InModuleScope DlScripts { Get-QBittorrentTorrent -BaseUrl 'http://localhost:8080' -Hash 'abc' })
        $found.Count | Should -Be 1
        $found[0].state | Should -Be 'pausedDL'
        $script:Handler.GetRequests()[0].Uri | Should -Be 'http://localhost:8080/api/v2/torrents/info?hashes=abc'
        $script:Handler.Enqueue((New-DlFakeResponse -Text '[]'))
        @(InModuleScope DlScripts { Get-QBittorrentTorrent -BaseUrl 'http://localhost:8080' -Tag 'dlrom-1' }).Count | Should -Be 0
        $script:Handler.GetRequests()[1].Uri | Should -Be 'http://localhost:8080/api/v2/torrents/info?tag=dlrom-1'
    }

    It 'reads the file list in qBittorrent order' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text '[{"name":"R/a.zip","size":1,"index":0},{"name":"R/b.zip","size":2,"index":1}]'))
        $files = @(InModuleScope DlScripts { Get-QBittorrentFile -BaseUrl 'http://localhost:8080' -Hash 'abc' })
        $files.Count | Should -Be 2
        $files[1].name | Should -Be 'R/b.zip'
    }

    It 'selects one file: everything to 0, then the target to 1' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text ''))
        $script:Handler.Enqueue((New-DlFakeResponse -Text ''))
        InModuleScope DlScripts { Set-QBittorrentSingleFile -BaseUrl 'http://localhost:8080' -Hash 'abc' -FileCount 3 -TargetIndex 2 }
        $requests = $script:Handler.GetRequests()
        $requests[0].Uri | Should -Be 'http://localhost:8080/api/v2/torrents/filePrio'
        $requests[0].Body | Should -Match 'id=0%7C1%7C2'
        $requests[0].Body | Should -Match 'priority=0'
        $requests[1].Body | Should -Match '(^|&)id=2(&|$)'
        $requests[1].Body | Should -Match 'priority=1'
    }

    It 'refuses a file index outside the torrent' {
        { InModuleScope DlScripts { Set-QBittorrentSingleFile -BaseUrl 'http://localhost:8080' -Hash 'abc' -FileCount 2 -TargetIndex 5 } } | Should -Throw '*outside*'
    }

    It 'stops a torrent with /torrents/stop' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text ''))
        InModuleScope DlScripts { Stop-QBittorrentTorrent -BaseUrl 'http://localhost:8080' -Hash 'abc' }
        $request = $script:Handler.GetRequests()[-1]
        $request.Uri | Should -Be 'http://localhost:8080/api/v2/torrents/stop'
        $request.Body | Should -Match 'hashes=abc'
    }

    It 'falls back from stop to pause for qBittorrent 4.x' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 404 -Text 'nope'))
        $script:Handler.Enqueue((New-DlFakeResponse -Text ''))
        InModuleScope DlScripts { Stop-QBittorrentTorrent -BaseUrl 'http://localhost:8080' -Hash 'abc' }
        $script:Handler.GetRequests()[-1].Uri | Should -Be 'http://localhost:8080/api/v2/torrents/pause'
    }

    It 'throws when neither stop endpoint answers' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 404 -Text 'nope'))
        $script:Handler.Enqueue((New-DlFakeResponse -Status 404 -Text 'nope'))
        { InModuleScope DlScripts { Stop-QBittorrentTorrent -BaseUrl 'http://localhost:8080' -Hash 'abc' } } | Should -Throw '*would not stop torrent abc*'
    }

    It 'falls back from start to resume for qBittorrent 4.x' {
        $script:Handler.Enqueue((New-DlFakeResponse -Status 404 -Text 'nope'))
        $script:Handler.Enqueue((New-DlFakeResponse -Text ''))
        InModuleScope DlScripts { Start-QBittorrentTorrent -BaseUrl 'http://localhost:8080' -Hash 'abc' }
        $script:Handler.GetRequests()[-1].Uri | Should -Be 'http://localhost:8080/api/v2/torrents/resume'
    }

    It 'removes the entry but keeps the files by default' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text ''))
        InModuleScope DlScripts { Remove-QBittorrentTorrent -BaseUrl 'http://localhost:8080' -Hash 'abc' }
        $script:Handler.GetRequests()[0].Body | Should -Match 'deleteFiles=false'
    }

    It 'adds a torrent stopped when asked' {
        $script:Handler.Enqueue((New-DlFakeResponse -Text 'Ok.'))
        InModuleScope DlScripts { Add-QBittorrentTorrent -BaseUrl 'http://localhost:8080' -Uri 'magnet:?xt=a' -SavePath 'D:\x' -Stopped }
        $body = $script:Handler.GetRequests()[0].Body
        $body | Should -Match 'stopped=true'
        $body | Should -Match 'paused=true'
    }
}
