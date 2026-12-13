Describe 'Standalone GetComputerHealth path check' {
    BeforeAll {
        $scriptPath = Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'Test-GchPath.ps1'
        $ast = [Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$null)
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
        $path = 'D:\IT\Tools\GCH\bin\Test-GchPath.ps1'
        $scope = @(Get-GchPathScope $path)
        $scope | Should -Be @('D:\IT','D:\IT\Tools','D:\IT\Tools\GCH','D:\IT\Tools\GCH\bin',$path)
    }

    It 'keeps drive roots and shared ancestors out of the repair plan' {
        $path = 'C:\Program Files\Get-ComputerHealth\bin\Test-GchPath.ps1'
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
        { Invoke-GchPathCheck 'D:\Shared\Get-ComputerHealth\bin\check.ps1' } | Should -Throw '*untrusted shared ancestor*'
        Should -Invoke Assert-ProtectedFilePath -Times 1 -Exactly -ParameterFilter { $Path -eq 'D:\Shared' -and $Directory }
        Should -Invoke Read-Host -Times 0
        Should -Invoke Save-GchAclBackup -Times 0
    }
}
