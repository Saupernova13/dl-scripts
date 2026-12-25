BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    # An .srt of <Count> cues, one every <Gap> seconds, each saying <Text>.
    function script:New-SrtText {
        param([int]$Count, [int]$Gap = 60, [string]$Text = 'I do not know what you are talking about, and it is not my problem.')
        $builder = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt $Count; $i++) {
            $start = [TimeSpan]::FromSeconds(30 + $i * $Gap)
            $end = $start.Add([TimeSpan]::FromSeconds(2))
            [void]$builder.Append(("{0}`r`n{1:hh\:mm\:ss},000 --> {2:hh\:mm\:ss},000`r`n{3}`r`n`r`n" -f ($i + 1), $start, $end, $Text))
        }
        $builder.ToString()
    }
    function script:New-BigFile {
        param([string]$Path, [long]$Size = 51MB)
        $stream = [System.IO.File]::Create($Path)
        $stream.SetLength($Size)
        $stream.Dispose()
    }
}

Describe 'Get-SubsVideo' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'takes a single file as it is, whatever its size' {
        $file = Join-Path $script:Root 'tiny.mkv'
        [System.IO.File]::WriteAllBytes($file, [byte[]](1, 2, 3))
        $found = @(InModuleScope DlScripts -Parameters @{ Root = $file } { Get-SubsVideo -Root $Root })
        $found.Count | Should -Be 1
        $found[0].FullName | Should -Be $file
    }

    It 'finds the big videos under a folder, leaving out samples, small files and other types' {
        $folder = Join-Path $script:Root 'Film (2000)'
        New-Item -ItemType Directory -Path $folder | Out-Null
        New-BigFile (Join-Path $folder 'Film.mkv')
        New-BigFile (Join-Path $folder 'Film.sample.mkv')
        New-BigFile (Join-Path $folder 'notes.iso')
        [System.IO.File]::WriteAllBytes((Join-Path $folder 'trailer.mp4'), [byte[]](1))
        $found = @(InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Get-SubsVideo -Root $Root })
        $found.Name | Should -Be @('Film.mkv')
    }
}

Describe 'Get-SubsSidecar' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Video = Join-Path $script:Root 'Film.mkv'
        New-BigFile $script:Video
        function script:Find-Sidecar {
            param([string]$Language = 'eng', [double]$Duration = 3000)
            $file = Get-Item -LiteralPath $script:Video
            @(InModuleScope DlScripts -Parameters @{ File = $file; Language = $Language; Duration = $Duration } { Get-SubsSidecar -Video $File -Duration $Duration -Language $Language })
        }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'accepts a subtitle file tagged with the language' {
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Film.eng.srt'), (New-SrtText -Count 50))
        $found = @(Find-Sidecar)
        $found.Count | Should -Be 1
        $found[0].File.Name | Should -Be 'Film.eng.srt'
        $found[0].Cues.Count | Should -Be 50
    }

    It 'accepts an .ass file and a .vtt without hours' {
        $lines = 0..49 | ForEach-Object { 'Dialogue: 0,0:{0:00}:30.00,0:{0:00}:32.00,Default,,0,0,0,,I do not know what you are talking about.' -f $_ }
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Film.eng.ass'), ("[Events]`r`n" + ($lines -join "`r`n")))
        $cues = 0..49 | ForEach-Object { "{0:00}:30.000 --> {0:00}:32.000`nI do not know what you are talking about.`n" -f $_ }
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Film.eng.vtt'), ("WEBVTT`n`n" + ($cues -join "`n")))
        $found = @(Find-Sidecar)
        @($found | ForEach-Object { $_.File.Name } | Sort-Object) | Should -Be @('Film.eng.ass', 'Film.eng.vtt')
        $found | ForEach-Object { $_.Cues.Count | Should -Be 50 }
    }

    It 'ignores an advert file, one that stops early, and one tagged for another language' {
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Film.eng.srt'), (New-SrtText -Count 3))
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Film.short.eng.srt'), (New-SrtText -Count 45 -Gap 5))
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Film.ger.srt'), (New-SrtText -Count 50 -Text 'Ich weiss nicht, wovon du redest, und das ist nicht mein Problem.'))
        Find-Sidecar | Should -BeNullOrEmpty
    }

    It 'takes an untagged file for English when its words are English' {
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Film.srt'), (New-SrtText -Count 50))
        @(Find-Sidecar).Count | Should -Be 1
    }

    It 'ignores a file not named after the video, which Jellyfin would not list' {
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Other.eng.srt'), (New-SrtText -Count 50))
        Find-Sidecar | Should -BeNullOrEmpty
    }

    It 'takes a short film''s file with few lines, but not the same file for a long film' {
        [System.IO.File]::WriteAllText((Join-Path $script:Root 'Film.eng.srt'), (New-SrtText -Count 25 -Gap 13))
        @(Find-Sidecar -Duration 390).Count | Should -Be 1
        Find-Sidecar -Duration 600 | Should -BeNullOrEmpty
    }
}

Describe 'Write-SubsFile' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'writes the shifted cues as UTF-8 and keeps the first original as .orig, once' {
        $target = Join-Path $script:Root 'Film.eng.srt'
        [System.IO.File]::WriteAllText($target, 'original')
        $cues = @([pscustomobject]@{ Start = 10; End = 12; Text = 'Hi.' })
        $sync = [pscustomobject]@{ Scale = 1.0; Offset = 5.0 }
        InModuleScope DlScripts -Parameters @{ Target = $target; Cues = $cues; Sync = $sync } { Write-SubsFile -Target $Target -Cue $Cues -Sync $Sync -KeepOriginal }
        InModuleScope DlScripts -Parameters @{ Target = $target; Cues = $cues; Sync = $sync } { Write-SubsFile -Target $Target -Cue $Cues -Sync $Sync -KeepOriginal }
        [System.IO.File]::ReadAllText($target) | Should -BeLike "1*00:00:15,000 --> 00:00:17,000*Hi.*"
        [System.IO.File]::ReadAllText("$target.orig") | Should -Be 'original'
        [System.IO.File]::ReadAllBytes($target)[0] | Should -Be ([byte][char]'1')
    }
}

Describe 'the remembered OpenSubtitles download limit' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is in effect right after a refusal, under the data root state folder' {
        InModuleScope DlScripts { Set-SubsDownloadLimit }
        (Join-Path (Join-Path $env:DL_DATA_HOME 'state') 'opensubtitles-limit.txt') | Should -Exist
        $end = InModuleScope DlScripts { Get-SubsDownloadLimitEnd }
        $end | Should -BeGreaterThan ([datetime]::UtcNow.AddHours(23))
    }

    It 'has lapsed after 25 hours, and the file goes' {
        $path = Join-Path (Join-Path $env:DL_DATA_HOME 'state') 'opensubtitles-limit.txt'
        New-Item -ItemType Directory -Path (Split-Path $path) -Force | Out-Null
        [System.IO.File]::WriteAllText($path, [datetime]::UtcNow.AddHours(-25).ToString('o'))
        InModuleScope DlScripts { Get-SubsDownloadLimitEnd } | Should -BeNullOrEmpty
        $path | Should -Not -Exist
    }

    It 'ignores a garbled file' {
        $path = Join-Path (Join-Path $env:DL_DATA_HOME 'state') 'opensubtitles-limit.txt'
        New-Item -ItemType Directory -Path (Split-Path $path) -Force | Out-Null
        [System.IO.File]::WriteAllText($path, 'not a time')
        InModuleScope DlScripts { Get-SubsDownloadLimitEnd } | Should -BeNullOrEmpty
    }

    It 'is not in effect without a file' {
        InModuleScope DlScripts { Get-SubsDownloadLimitEnd } | Should -BeNullOrEmpty
    }
}
