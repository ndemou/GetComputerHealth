Describe 'Standalone GetComputerHealth path check' {
    BeforeAll {
        $scriptPath = Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'TestAndFix-PathSecurity.ps1'
        $ast = [Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$null)
        $script:pathSecurityAst = $ast
        foreach ($statement in $ast.EndBlock.Statements) {
            if ($statement -is [Management.Automation.Language.FunctionDefinitionAst]) {
                . ([scriptblock]::Create($statement.Extent.Text))
            }
        }
        Initialize-GchAclNative
        $file = 'O:BAD:P(XD;;FRFX;;;IU;(!(Member_of {SID(BA)})))(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;IU)'
        $folder = 'O:BAD:P(XD;OICI;FRFX;;;IU;(!(Member_of {SID(BA)})))(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)(A;OIIO;FR;;;IU)(A;CI;FRFX;;;IU)'
    }

    It 'includes IT and every component below it, even above a nested install root' {
        $path = 'D:\IT\Tools\GCH\bin\TestAndFix-PathSecurity.ps1'
        $scope = @(Get-GchPathScope $path)
        $scope | Should -Be @('D:\IT','D:\IT\Tools','D:\IT\Tools\GCH','D:\IT\Tools\GCH\bin',$path)
    }

    It 'keeps drive roots and shared ancestors out of the repair plan' {
        $path = 'C:\Program Files\Get-ComputerHealth\bin\TestAndFix-PathSecurity.ps1'
        $scope = @(Get-GchPathScope $path)
        $scope[0] | Should -Be 'C:\Program Files\Get-ComputerHealth'
        @(Get-GchPathScope 'D:\IT-old\bin\check.ps1')[0] | Should -Be 'D:\IT-old\bin'
        { Get-GchPathScope 'C:\IT\..\bin\check.ps1' } | Should -Throw '*canonical*'
        { Get-GchPathScope 'C:\checkout\check.ps1' } | Should -Throw '*installed bin*'
    }

    It 'recognizes exactly the v9 protected DACL as eligible for automatic changes' {
        $strict = 'O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)'
        Get-GchAclState ([Security.AccessControl.RawSecurityDescriptor]::new($strict)) $false | Should -Be 'Admin-only'
        foreach ($other in @($strict.Replace('D:P','D:'), $strict.Replace('O:BA','O:BU'), ($strict + '(A;;FR;;;BU)'))) {
            Get-GchAclState ([Security.AccessControl.RawSecurityDescriptor]::new($other)) $false | Should -Not -BeIn 'Ready','Admin-only'
        }
    }

    It 'recognizes the tested rules, including a different order of allows' {
        Get-GchAclState ([Security.AccessControl.RawSecurityDescriptor]::new($folder)) $true | Should -Be 'Ready'
        Get-GchAclState ([Security.AccessControl.RawSecurityDescriptor]::new($file)) $false | Should -Be 'Ready'
    }

    It 'requires confirmation for a missing, altered or late conditional Deny and all extra grants' {
        $denied = $file.Substring(7, $file.IndexOf('(A;') - 7)
        $allows = $file.Replace($denied, '')
        foreach ($bad in @(
            $allows
            $allows + $denied
            $file.Replace('SID(BA)', 'SID(BU)')
            $file.Replace('FR;;;IU', 'FA;;;IU')
            $file + '(A;;FR;;;BU)'
        )) {
            Get-GchAclState ([Security.AccessControl.RawSecurityDescriptor]::new($bad)) $false | Should -Not -BeIn 'Ready','Admin-only'
        }
    }

    It 'shows the full repair preview for an inherited CREATOR OWNER grant' {
        $before = 'O:BAD:AI(A;OICIID;FA;;;SY)(A;OICIID;FA;;;BA)(A;OICIID;0x1200a9;;;BU)(A;CIID;LC;;;BU)(A;CIID;DC;;;BU)(A;OICIIOID;GA;;;CO)'
        $descriptor = [Security.AccessControl.RawSecurityDescriptor]::new($before)
        $change = [pscustomobject]@{
            Path = 'C:\IT'
            Directory = $true
            State = Get-GchAclState $descriptor $true
            Original = $descriptor
            Before = $before
            Target = Get-AdminReadDescriptor -Directory
        }
        $preview = Show-GchAclPlan @($change) 6>&1 | Out-String -Width 500
        $preview | Should -Match 'S-1-3-0 GENERIC_ALL'
        $preview | Should -Match 'S-1-5-32-545 CreateDirectories'
        $preview | Should -Match 'Proposed owner and DACL'
        $change.State | Should -Not -BeIn 'Ready','Admin-only'
    }

    It 'keeps generic, file-specific and unknown bits visible in mixed access masks' {
        $rights = Format-FileAccessMask (0x80000000 -bor 0x61000002) -Directory
        $rights | Should -Be 'GENERIC_READ, GENERIC_WRITE, GENERIC_EXECUTE, CreateFiles, 0x01000000'
    }

    It 'does not prompt or attempt any changes when an ancestor fails preflight' {
        Mock Assert-ProtectedFilePath { throw 'untrusted shared ancestor' }
        Mock Read-Host { throw 'unexpected prompt' }
        Mock Save-GchAclBackup { throw 'unexpected backup' }
        { Invoke-PathSecurityPlan -Paths (Get-GchPathScope 'D:\Shared\Get-ComputerHealth\bin\check.ps1') } | Should -Throw '*untrusted shared ancestor*'
        Should -Invoke Assert-ProtectedFilePath -Times 1 -Exactly -ParameterFilter { $Path -eq 'D:\Shared' -and $Directory }
        Should -Invoke Read-Host -Times 0
        Should -Invoke Save-GchAclBackup -Times 0
    }

    It 'only selects the explicit target and rejects roots and relative paths' {
        @(Get-GchPathScope 'C:\IT\Nested\' -Explicit) | Should -Be @('C:\IT\Nested')
        foreach ($bad in 'C:\','C:\Windows','D:\Users','..\bin','C:\IT\..\bin') {
            { Get-GchPathScope $bad -Explicit } | Should -Throw
        }
    }

    Context 'recursive selection on a temporary tree' {
        BeforeEach {
            $testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString())
            $null = [IO.Directory]::CreateDirectory("$testRoot\nested")
            [IO.File]::WriteAllText("$testRoot\nested\child.txt", 'data')
            Mock Assert-ProtectedFilePath {}
            Mock Test-PrivilegedProcess { $true }
            Mock Test-CanPromptForPath { $true }
            Mock Read-Host { '' }
            # Stop before every possible write, even if an unexpected path is taken.
            Mock Save-GchAclBackup { throw 'backup boundary' }
        }

        It 'includes nested files only when requested and detects a stale plan' {
            $one = [GchPathAcl]::Scan(@($testRoot), $false)
            $one.Count | Should -Be 1
            $all = [GchPathAcl]::Scan(@($testRoot), $true)
            $all.Count | Should -Be 3
            [IO.File]::WriteAllText("$testRoot\late.txt", 'later')
            { [GchPathAcl]::Check(@($testRoot), $true, $all, $false) } | Should -Throw '*Unexpected new object*'
        }

        It 'previews without a prompt or backup even with AutoFix' {
            $preview = Invoke-PathSecurityPlan -Paths $testRoot -Recurse -AutoFix -WhatIfOnly 6>&1 | Out-String -Width 500
            $preview | Should -Match 'Changes needed on 3'
            $preview | Should -Match 'Proposed owner and DACL'
            $preview | Should -Not -Match 'Why change these permissions'
            Should -Invoke Read-Host -Times 0
            Should -Invoke Save-GchAclBackup -Times 0
        }

        It 'explains the risk and the documented ACL before asking, then cancels on an empty answer' {
            Mock Read-Host { Write-Host 'PROMPT'; '' }
            $output = (Invoke-PathSecurityPlan -Paths $testRoot -Recurse 6>&1) -join "`n"
            $output | Should -Match '(?s)local administrators.*replace a file or directory.*SYSTEM or a Domain Admin'
            $help = $ast.GetHelpContent().Description
            $start = $help.IndexOf('What permissions does a repair set?')
            $rules = $help.Substring($start, $help.IndexOf('When does the tool ask for approval?') - $start).Trim()
            $output | Should -Match ('(?s)Why change these permissions.*' + [regex]::Escape($rules) + '.*PROMPT')
            Should -Invoke Read-Host -Times 1 -Exactly
            Should -Invoke Save-GchAclBackup -Times 0
        }

        It 'explains a recursive admin-only upgrade without claiming a write risk' {
            Mock Get-GchAclState { 'Admin-only' }
            $output = Invoke-PathSecurityPlan -Paths $testRoot -Recurse 6>&1 | Out-String
            $output | Should -Match 'Access is already limited'
            $output | Should -Not -Match 'privileged task'
            $output | Should -Match 'Deny Read and Execute'
            Should -Invoke Read-Host -Times 1 -Exactly
        }

        It 'keeps the short plan in a non-interactive host' {
            Mock Test-CanPromptForPath { $false }
            $output = Invoke-PathSecurityPlan -Paths $testRoot 6>&1 | Out-String
            $output | Should -Match 'Proposed owner and DACL'
            $output | Should -Not -Match 'Why change these permissions'
        }

        It 'does not prompt or explain repairs for an already secure path' {
            Mock Get-GchAclState { 'Ready' }
            $output = Invoke-PathSecurityPlan -Paths $testRoot 6>&1 | Out-String -Width 500
            $output | Should -Match 'No changes needed'
            $output | Should -Not -Match 'Why change these permissions'
            Should -Invoke Read-Host -Times 0
        }

        It 'repairs an insecure tree with AutoFix and leaves its sibling alone' {
            # Exercise the real handle-based writes as the test user. Keep all
            # grants and the backup in TestDrive, without requiring elevation.
            $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $sibling = Join-Path $TestDrive 'sibling.txt'
            [IO.File]::WriteAllText($sibling, 'untouched')
            $before = (Get-Acl -LiteralPath $sibling).Sddl
            $snapshot = Join-Path $TestDrive 'owners-and-dacls.tsv'
            Mock Get-AdminReadDescriptor {
                $flags = if ($Directory) { 'OICI' } else { '' }
                [Security.AccessControl.RawSecurityDescriptor]::new("O:$($sid)D:P(A;$flags;FA;;;$sid)")
            }
            Mock Save-GchAclBackup {
                [IO.File]::WriteAllLines($snapshot, [string[]]@($Changes | ForEach-Object { $_.Path + [char]9 + $_.Before }))
                $snapshot
            }
            $original = [GchPathAcl]::Scan(@($testRoot), $true)
            $output = Invoke-PathSecurityPlan -Paths $testRoot -AutoFix -Recurse 6>&1 | Out-String
            $output | Should -Not -Match 'Why change these permissions'
            Should -Invoke Read-Host -Times 0
            Should -Invoke Assert-ProtectedFilePath -Times 2 -Exactly -ParameterFilter { $Path -eq $TestDrive }
            Should -Invoke Assert-ProtectedFilePath -Times 1 -Exactly -ParameterFilter { $Path -eq $testRoot }
            $saved = [IO.File]::ReadAllLines($snapshot)
            $saved.Count | Should -Be 3
            foreach ($item in $original) {
                $saved | Should -Contain ($item.Path + [char]9 + $item.Before)
                $actual = Get-Acl -LiteralPath $item.Path
                $actual.AreAccessRulesProtected | Should -BeTrue
                $actual.GetOwner([Security.Principal.SecurityIdentifier]).Value | Should -Be $sid
                $actual.Access.Count | Should -Be 1
            }
            (Get-Acl -LiteralPath $sibling).Sddl | Should -Be $before
        }

        It 'reaches backup without prompting only when AutoFix is used' {
            { Invoke-PathSecurityPlan -Paths $testRoot -AutoFix -Recurse } | Should -Throw '*backup boundary*'
            Should -Invoke Read-Host -Times 0
            Should -Invoke Save-GchAclBackup -Times 1 -Exactly -ParameterFilter { $Changes.Count -eq 3 }
        }
    }
}
