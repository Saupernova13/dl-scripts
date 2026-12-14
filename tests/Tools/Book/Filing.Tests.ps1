BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Get-Target {
        param([string]$Root, $Book)
        InModuleScope DlScripts -Parameters @{ Root = $Root; Book = $Book } { Get-BookTargetPath -Root $Root -Book $Book }
    }
    function script:New-Book {
        param([string]$Kind, [string]$Author, [string]$Title, [int]$Year, [string]$Ext = 'epub')
        [pscustomobject]@{ Kind = $Kind; Author = $Author; Title = $Title; Year = $Year; Ext = $Ext; Md5 = 'abc123' }
    }
}

Describe 'Format-BookAuthor' {
    It 'formats <In>' -ForEach @(
        @{ In = 'Shaara, Jeff'; Out = 'Jeff Shaara' }
        @{ In = 'James (James Stewart) Stewart'; Out = 'James Stewart' }
        @{ In = 'Stewart, James; Clegg, Daniel'; Out = 'James Stewart' }
        @{ In = 'James Stewart, Daniel K. Clegg'; Out = 'James Stewart' }
        @{ In = ''; Out = 'Unknown Author' }
        @{ In = ' ; (anonymous)'; Out = 'Unknown Author' }
    ) {
        InModuleScope DlScripts -Parameters @{ In = $In } { Format-BookAuthor -Author $In } | Should -Be $Out
    }
}

Describe 'Get-BookTargetPath' {
    BeforeEach { $script:Root = New-DlTestRoot }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'files a novel under Novels' {
        Get-Target $script:Root (New-Book novel 'Shaara, Jeff' 'Gods & Generals' 1996) |
            Should -Be (Join-Path $script:Root (Join-Path 'Novels' (Join-Path 'Jeff Shaara' 'Gods & Generals - Jeff Shaara (1996).epub')))
    }

    It 'files a textbook under Textbooks, omits a zero year and makes a colon safe' {
        Get-Target $script:Root (New-Book textbook 'James (James Stewart) Stewart' 'Calculus: Early Transcendentals' 0 'pdf') |
            Should -Be (Join-Path $script:Root (Join-Path 'Textbooks' (Join-Path 'James Stewart' 'Calculus - Early Transcendentals - James Stewart.pdf')))
    }

    It 'title-cases an all-caps title' {
        Get-Target $script:Root (New-Book novel 'William Golding' 'LORD OF THE FLIES' 2010) |
            Should -Be (Join-Path $script:Root (Join-Path 'Novels' (Join-Path 'William Golding' 'Lord Of The Flies - William Golding (2010).epub')))
    }

    It 'cuts a long title to 120 characters' {
        $path = Get-Target $script:Root (New-Book novel 'A B' ('x' * 200) 2000)
        (Split-Path -Leaf $path) | Should -Be (('x' * 120) + ' - A B (2000).epub')
    }

    It 'files an author-less book under Unknown Author' {
        Get-Target $script:Root (New-Book novel '' 'Orphan' 0) |
            Should -Be (Join-Path $script:Root (Join-Path 'Novels' (Join-Path 'Unknown Author' 'Orphan - Unknown Author.epub')))
    }

    It 'falls back to the md5 when the title has nothing usable' {
        (Split-Path -Leaf (Get-Target $script:Root (New-Book novel 'A B' '???' 0))) | Should -Be 'abc123 - A B.epub'
    }

    It 'reuses an existing author folder spelled differently' {
        $existing = Join-Path $script:Root (Join-Path 'Novels' 'J R R Tolkien')
        New-Item -ItemType Directory -Path $existing -Force | Out-Null
        (Split-Path -Parent (Get-Target $script:Root (New-Book novel 'J.R.R. Tolkien' 'The Hobbit' 1937))) | Should -Be $existing
    }
}
