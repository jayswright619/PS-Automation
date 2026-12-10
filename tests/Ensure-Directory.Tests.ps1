BeforeAll {
    $scriptPath = Join-Path $PSScriptRoot '../scripts/Ensure-Directory.ps1'
}

Describe 'Ensure-Directory' {
    It 'creates a directory and missing parents' {
        $path = Join-Path $TestDrive 'parent/child'

        & $scriptPath -Path $path

        Test-Path -LiteralPath $path -PathType Container | Should -BeTrue
    }

    It 'leaves an existing directory and its contents unchanged' {
        $path = Join-Path $TestDrive 'existing'
        $file = Join-Path $path 'content.txt'
        New-Item -Path $path -ItemType Directory | Out-Null
        Set-Content -LiteralPath $file -Value 'existing content'

        & $scriptPath -Path $path

        Get-Content -LiteralPath $file | Should -Be 'existing content'
    }

    It 'does not create a directory with WhatIf' {
        $path = Join-Path $TestDrive 'preview'

        & $scriptPath -Path $path -WhatIf

        Test-Path -LiteralPath $path | Should -BeFalse
    }

    It 'fails when a file already exists at the path' {
        $path = Join-Path $TestDrive 'file'
        Set-Content -LiteralPath $path -Value 'existing content'

        { & $scriptPath -Path $path } | Should -Throw
        Get-Content -LiteralPath $path | Should -Be 'existing content'
    }
}
