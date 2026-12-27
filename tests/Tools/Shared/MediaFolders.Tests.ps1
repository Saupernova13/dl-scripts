BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Resolve-DlChildFolder' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'reuses an existing folder whose name differs only in punctuation, case and spacing' -TestCases @(
        @{ Existing = 'J R R Tolkien'; Name = 'J.R.R. Tolkien' }
        @{ Existing = 'J.R.R. Tolkien'; Name = 'J R R Tolkien' }
        @{ Existing = 'jeff shaara'; Name = 'Jeff  Shaara' }
        @{ Existing = 'Frank Herbert'; Name = 'Frank-Herbert' }
    ) {
        New-Item -ItemType Directory -Path (Join-Path $script:Root $Existing) | Out-Null
        $found = InModuleScope DlScripts -Parameters @{ Root = $script:Root; Name = $Name } { Resolve-DlChildFolder -Parent $Root -Name $Name }
        $found | Should -Be (Join-Path $script:Root $Existing)
    }

    It 'returns a new safe path, creating nothing, when no child matches' {
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'Someone Else') | Out-Null
        $found = InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Resolve-DlChildFolder -Parent $Root -Name 'Who: Is "This"?' }
        $found | Should -Be (Join-Path $script:Root 'Who - Is This')
        Test-Path -LiteralPath $found | Should -BeFalse
    }

    It 'handles a parent that does not exist yet' {
        $parent = Join-Path $script:Root 'missing'
        (InModuleScope DlScripts -Parameters @{ Parent = $parent } { Resolve-DlChildFolder -Parent $Parent -Name 'A B' }) | Should -Be (Join-Path $parent 'A B')
        Test-Path -LiteralPath $parent | Should -BeFalse
    }

    It 'ignores a file with a matching name and picks the same folder every time' {
        New-Item -ItemType File -Path (Join-Path $script:Root 'a b') | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'A.B') | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'A-B') | Out-Null
        $call = { InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Resolve-DlChildFolder -Parent $Root -Name 'a b' } }
        $first = & $call
        $first | Should -BeIn @((Join-Path $script:Root 'A.B'), (Join-Path $script:Root 'A-B'))
        & $call | Should -Be $first
    }
}

Describe 'Find-DlExistingFile' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        New-Item -ItemType File -Path (Join-Path $script:Root 'Gods & Generals - Jeff Shaara (1996).epub') | Out-Null
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'finds a file by base-name key and extension' -TestCases @(
        @{ Name = 'Gods & Generals - Jeff Shaara (1996)'; Extension = 'epub' }
        @{ Name = 'gods generals jeff shaara 1996'; Extension = '.epub' }
        @{ Name = 'Gods and Generals - Jeff Shaara (1996)'; Extension = 'EPUB'; Missing = $true }
    ) {
        $found = InModuleScope DlScripts -Parameters @{ Root = $script:Root; Name = $Name; Extension = $Extension } { Find-DlExistingFile -Folder $Root -Name $Name -Extension $Extension }
        if ($Missing) { $found | Should -BeNullOrEmpty } else { $found.Name | Should -Be 'Gods & Generals - Jeff Shaara (1996).epub' }
    }

    It 'does not match another extension, a .part file or a missing folder' {
        New-Item -ItemType File -Path (Join-Path $script:Root 'Other - A.pdf.part') | Out-Null
        (InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Find-DlExistingFile -Folder $Root -Name 'Gods & Generals - Jeff Shaara (1996)' -Extension 'pdf' }) | Should -BeNullOrEmpty
        (InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Find-DlExistingFile -Folder $Root -Name 'Other - A' -Extension 'pdf' }) | Should -BeNullOrEmpty
        (InModuleScope DlScripts -Parameters @{ Root = $script:Root } { Find-DlExistingFile -Folder (Join-Path $Root 'nope') -Name 'x' -Extension 'pdf' }) | Should -BeNullOrEmpty
    }
}

Describe 'Remove-DlEmptyShowFolder' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Tv = Join-Path $script:Root 'TV'
        $script:Season = Join-Path $script:Tv 'Show/Season 04'
        New-Item -ItemType Directory -Path $script:Season -Force | Out-Null
        InModuleScope DlScripts { Set-DlLogOption -Quiet:$true }
        # The anime root throws: a disconnected drive must only skip that root.
        Mock -ModuleName DlScripts Select-DlDestination { if ($Media -eq 'tv') { @{ Path = $script:Tv } } else { throw 'F: is away' } }
        $script:Clean = { param($Path) InModuleScope DlScripts -Parameters @{ Path = $Path } { Remove-DlEmptyShowFolder -Path $Path } }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'removes the empty season and show folders but never the library root' {
        & $script:Clean $script:Season
        Test-Path -LiteralPath (Join-Path $script:Tv 'Show') | Should -BeFalse
        Test-Path -LiteralPath $script:Tv | Should -BeTrue
    }

    It 'keeps a folder with any file in it, and its parents' {
        [System.IO.File]::WriteAllBytes((Join-Path $script:Season 'a.part'), [byte[]](1))
        & $script:Clean $script:Season
        Test-Path -LiteralPath (Join-Path $script:Season 'a.part') | Should -BeTrue
    }

    It 'keeps the show folder while another season is in it' {
        New-Item -ItemType Directory -Path (Join-Path $script:Tv 'Show/Season 01') | Out-Null
        & $script:Clean $script:Season
        Test-Path -LiteralPath $script:Season | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Tv 'Show/Season 01') | Should -BeTrue
    }

    It 'leaves the root itself and a path outside the roots alone' {
        $outside = Join-Path $script:Root 'Other/Empty'
        New-Item -ItemType Directory -Path $outside -Force | Out-Null
        & $script:Clean $outside
        & $script:Clean $script:Tv
        Test-Path -LiteralPath $outside | Should -BeTrue
        Test-Path -LiteralPath $script:Tv | Should -BeTrue
    }

    It 'does not ask for the roots when the path does not exist' {
        & $script:Clean (Join-Path $script:Tv 'Gone')
        Should -Invoke -ModuleName DlScripts Select-DlDestination -Times 0 -Exactly
    }
}
