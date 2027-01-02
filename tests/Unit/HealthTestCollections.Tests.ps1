Describe 'Health tests with a single pipeline result' {
  BeforeAll {
    $folder = Join-Path $PSScriptRoot '..\..\health-tests'
    . (Join-Path $folder 'HealthTest-PagefileSanity.ps1')
    . (Join-Path $folder 'HealthTest-SingleDefaultGateway.ps1')
    . (Join-Path $folder 'HealthTest-LargeDirectories.ps1')
    . (Join-Path $folder 'helper-regarding-service-and-executable-resolution.ps1')
  }

  It 'accepts one sufficiently large pagefile on the system drive' {
    Mock Get-CimInstance { [pscustomobject]@{ AutomaticManagedPagefile = $true } }
    Mock Get-CimInstance {
      [pscustomobject]@{ Name = "$env:SystemDrive\pagefile.sys"; AllocatedBaseSize = 4096; CurrentUsage = 100 }
    } -ParameterFilter { $ClassName -eq 'Win32_PageFileUsage' }
    Mock Get-ItemProperty { [pscustomobject]@{ PagingFiles = @() } } -ParameterFilter { $Name -eq 'PagingFiles' }

    $result = HealthTest-PagefileSanity -RequireOnSystemDrive 3>&1
    "$result" | Should -Match '^\[PASS\]'
  }

  It 'reports no disconnect for two gateways on one connected interface' {
    Mock Get-NetRoute {
      foreach ($i in 1, 2) {
        [pscustomobject]@{
          InterfaceAlias = 'LAN'; ifIndex = 1; NextHop = "192.0.2.$i"
          State = 'Active'; RouteMetric = $i; InterfaceMetric = 5
        }
      }
    }
    Mock Get-NetIPInterface {
      [pscustomobject]@{ InterfaceAlias = 'LAN'; ConnectionState = 'Connected'; AutomaticMetric = $true; InterfaceMetric = 5 }
    }

    $result = Test-MultipleGatewayConfiguration 3>&1
    "$result" | Should -Match '^\[info\]'
    "$result" | Should -Not -Match 'not Connected'
  }

  It 'reports a single extension for four files of the same type' {
    Mock Get-ChildItem {
      1..4 | ForEach-Object { [pscustomobject]@{ Extension = '.log'; LastWriteTime = [datetime]'2026-01-01'; Length = 123 } }
    } -ParameterFilter { $LiteralPath -eq 'fixture' }

    (Get-DirFileProfile -Path 'fixture').top_exts | Should -Be 'all .log'
  }

  It 'keeps the complete executable as argv[0] when there are no arguments' {
    $argv = Split-FirstTokenWin32Argv '"C:\Program Files\Example.exe"'
    $argv[0] | Should -Be 'C:\Program Files\Example.exe'
  }
}
