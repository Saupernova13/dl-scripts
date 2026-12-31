BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Add-DlTorrent' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        # qBittorrent's settings file is looked up in the test root, never this PC's.
        $script:AppData = $env:APPDATA
        $env:APPDATA = $script:Root
        Mock -ModuleName DlScripts Test-DlWindows { $true }
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('^POST http://[^/]+/api/v2/torrents/add', (New-DlFakeResponse -Text 'Ok.'))
        $script:Save = Join-Path $script:Root 'Manga/Manhwa/Solo Leveling'
    }
    AfterEach {
        $env:APPDATA = $script:AppData
        Reset-DlFakeHttp
        Remove-DlTestRoot -Root $script:Root
    }

    It 'leaves qbittorrent.url empty so the address follows qBittorrent''s own settings' {
        (InModuleScope DlScripts { (Get-DlConfig -Section 'qbittorrent').url }) | Should -BeNullOrEmpty
    }

    It 'reads the Web UI port from the settings file, else falls back to 8080' {
        InModuleScope DlScripts -Parameters @{ Root = $script:Root } {
            $ini = Join-Path $Root 'qBittorrent.ini'
            [System.IO.File]::WriteAllText($ini, "[Preferences]`r`nWebUI\Port=9123`r`nWebUI\Username=x`r`n")
            Get-QBittorrentWebUiPort -SettingsPath $ini | Should -Be 9123
            [System.IO.File]::WriteAllText($ini, "[Preferences]`r`nWebUI\Address=*`r`n")
            Get-QBittorrentWebUiPort -SettingsPath $ini | Should -Be 0
            Get-QBittorrentWebUiPort -SettingsPath (Join-Path $Root 'missing.ini') | Should -Be 0
        }
    }

    It 'reads the Flatpak''s settings file on Linux, unless a native one exists' {
        Mock -ModuleName DlScripts Test-DlWindows { $false }
        Mock -ModuleName DlScripts Get-DlHomeDir { $script:Root }
        $native = Join-Path $script:Root '.config/qBittorrent/qBittorrent.conf'
        $flatpak = Join-Path $script:Root '.var/app/org.qbittorrent.qBittorrent/config/qBittorrent/qBittorrent.conf'
        InModuleScope DlScripts { Get-QBittorrentSettingsPath } | Should -Be $native
        New-Item -ItemType File -Path $flatpak -Force | Out-Null
        InModuleScope DlScripts { Get-QBittorrentSettingsPath } | Should -Be $flatpak
        New-Item -ItemType File -Path $native -Force | Out-Null
        InModuleScope DlScripts { Get-QBittorrentSettingsPath } | Should -Be $native
    }

    It 'uses the port found in qBittorrent''s settings when the config sets no url' {
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'qBittorrent') | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'qBittorrent\qBittorrent.ini'), "WebUI\Port=9123`r`n")
        InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'x' -Title 'T' -Uri 'magnet:?x' -SavePath $Save } | Out-Null
        [string]$script:Http.GetRequests()[0].Uri | Should -Be 'http://localhost:9123/api/v2/torrents/add'
    }

    It 'creates the save folder, adds the torrent and returns the queued result' {
        $result = InModuleScope DlScripts -Parameters @{ Save = $script:Save } {
            Add-DlTorrent -Tool 'manga' -Title 'Solo Leveling v01-14' -Uri 'magnet:?xt=urn:btih:abc' -SavePath $Save
        }
        Test-Path -LiteralPath $script:Save -PathType Container | Should -BeTrue
        $request = $script:Http.GetRequests()[0]
        [string]$request.Uri | Should -Be 'http://localhost:8080/api/v2/torrents/add'
        $sent = [uri]::UnescapeDataString($request.Body.Replace('+', ' ')) -split '&'
        $sent | Should -Contain 'urls=magnet:?xt=urn:btih:abc'
        $sent | Should -Contain "savepath=$($script:Save)"
        $result.tool | Should -Be 'manga'
        $result.status | Should -Be 'queued'
        $result.title | Should -Be 'Solo Leveling v01-14'
        $result.destination | Should -Be $script:Save
    }

    It 'uploads torrent bytes when given them instead of a link' {
        $result = InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'game' -Title 'T' -TorrentBytes ([System.Text.Encoding]::ASCII.GetBytes('d4:infoe')) -TorrentName 'g.torrent' -SavePath $Save }
        $body = $script:Http.GetRequests()[0].Body
        $body | Should -BeLike '*filename="g.torrent"*d4:infoe*'
        $body | Should -Not -BeLike '*name="urls"*'
        $result.status | Should -Be 'queued'
    }

    It 'passes the content layout on only when given' {
        InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'anime' -Title 'T' -Uri 'magnet:?x' -SavePath $Save } | Out-Null
        InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'anime' -Title 'T' -Uri 'magnet:?x' -SavePath $Save -ContentLayout NoSubfolder } | Out-Null
        $script:Http.GetRequests()[0].Body | Should -Not -Match 'contentLayout'
        $script:Http.GetRequests()[1].Body | Should -Match 'contentLayout=NoSubfolder'
    }

    It 'adds the caller''s data to the result' {
        $result = InModuleScope DlScripts -Parameters @{ Save = $script:Save } {
            Add-DlTorrent -Tool 'manga' -Title 'T' -Uri 'magnet:?x' -SavePath $Save -Data @{ seeders = 30; size = '1 GiB' }
        }
        $result.seeders | Should -Be 30
        $result.size | Should -Be '1 GiB'
        $result.destination | Should -Be $script:Save
    }

    It 'uses the url from config.json' {
        Set-DlTestConfig @{ qbittorrent = @{ url = 'http://deck:9090' } }
        InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'x' -Title 'T' -Uri 'magnet:?x' -SavePath $Save } | Out-Null
        [string]$script:Http.GetRequests()[0].Uri | Should -Be 'http://deck:9090/api/v2/torrents/add'
    }

    It 'returns no result when qBittorrent refuses' {
        $script:Http = Use-DlFakeHttp
        $script:Http.AddRoute('/api/v2/torrents/add', (New-DlFakeResponse -Text 'Fails.'))
        { InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'x' -Title 'T' -Uri 'magnet:?x' -SavePath $Save } } | Should -Throw '*rejected*'
    }
}
