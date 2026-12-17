BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Add-DlTorrent' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $script:Added = @{ Args = $null }
        Mock -ModuleName DlScripts Add-QBittorrentTorrent { $script:Added.Args = @{ BaseUrl = $BaseUrl; Uri = $Uri; SavePath = $SavePath; ContentLayout = $ContentLayout } }
        $script:Save = Join-Path $script:Root 'Manga/Manhwa/Solo Leveling'
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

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
        Mock -ModuleName DlScripts Get-QBittorrentWebUiPort { 9123 }
        InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'x' -Title 'T' -Uri 'magnet:?x' -SavePath $Save } | Out-Null
        $script:Added.Args.BaseUrl | Should -Be 'http://localhost:9123'
    }

    It 'creates the save folder, adds the torrent and returns the queued result' {
        Mock -ModuleName DlScripts Get-QBittorrentWebUiPort { 0 }
        $result = InModuleScope DlScripts -Parameters @{ Save = $script:Save } {
            Add-DlTorrent -Tool 'manga' -Title 'Solo Leveling v01-14' -Uri 'magnet:?xt=urn:btih:abc' -SavePath $Save
        }
        Test-Path -LiteralPath $script:Save -PathType Container | Should -BeTrue
        $script:Added.Args.BaseUrl | Should -Be 'http://localhost:8080'
        $script:Added.Args.Uri | Should -Be 'magnet:?xt=urn:btih:abc'
        $script:Added.Args.SavePath | Should -Be $script:Save
        $result.tool | Should -Be 'manga'
        $result.status | Should -Be 'queued'
        $result.title | Should -Be 'Solo Leveling v01-14'
        $result.destination | Should -Be $script:Save
    }

    It 'uploads torrent bytes when given them instead of a link' {
        $script:Added.Args = $null
        Mock -ModuleName DlScripts Add-QBittorrentTorrent { $script:Added.Args = @{ Bytes = $TorrentBytes; Name = $TorrentName; Uri = $PSBoundParameters['Uri'] } }
        $result = InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'game' -Title 'T' -TorrentBytes ([byte[]](1, 2, 3)) -TorrentName 'g.torrent' -SavePath $Save }
        $script:Added.Args.Bytes | Should -Be @(1, 2, 3)
        $script:Added.Args.Name | Should -Be 'g.torrent'
        $script:Added.Args.Uri | Should -BeNullOrEmpty
        $result.status | Should -Be 'queued'
    }

    It 'passes the content layout on only when given' {
        InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'anime' -Title 'T' -Uri 'magnet:?x' -SavePath $Save } | Out-Null
        $script:Added.Args.ContentLayout | Should -BeNullOrEmpty
        InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'anime' -Title 'T' -Uri 'magnet:?x' -SavePath $Save -ContentLayout NoSubfolder } | Out-Null
        $script:Added.Args.ContentLayout | Should -Be 'NoSubfolder'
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
        New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $env:DL_CONFIG_HOME 'config.json'), '{"qbittorrent":{"url":"http://deck:9090"}}')
        InModuleScope DlScripts { Clear-DlConfigCache }
        InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'x' -Title 'T' -Uri 'magnet:?x' -SavePath $Save } | Out-Null
        $script:Added.Args.BaseUrl | Should -Be 'http://deck:9090'
    }

    It 'returns no result when qBittorrent refuses' {
        Mock -ModuleName DlScripts Add-QBittorrentTorrent { throw 'qBittorrent rejected it' }
        { InModuleScope DlScripts -Parameters @{ Save = $script:Save } { Add-DlTorrent -Tool 'x' -Title 'T' -Uri 'magnet:?x' -SavePath $Save } } | Should -Throw '*rejected*'
    }
}
