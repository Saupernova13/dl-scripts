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
