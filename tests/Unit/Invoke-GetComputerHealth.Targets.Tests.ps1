Describe 'Invoke-GetComputerHealth domain server targets' {
  BeforeAll {
    $scriptPath = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Invoke-GetComputerHealth.ps1'
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
      throw ($parseErrors | Out-String)
    }

    # Run the wrapper's target selection without starting updates or health checks.
    $start = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.IfStatementAst] -and
        $node.Clauses[0].Item1.Extent.Text -eq '-not $Computers'
      }, $true)
    $end = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Extent.Text -eq '$targets = @($targets | Sort-Object)'
      }, $true)
    if (-not $start -or -not $end -or $end.Extent.StartOffset -le $start.Extent.StartOffset) {
      throw 'Could not locate target selection in Invoke-GetComputerHealth.ps1.'
    }
    $offset = $start.Extent.StartOffset
    $selectTargets = [scriptblock]::Create($ast.Extent.Text.Substring($offset, $end.Extent.EndOffset - $offset))

    function Get-DomainServers {
      'DC02.example.test', 'DC01.example.test', 'TERMINAL-SRV.example.test', 'EXCLUDED.example.test'
    }
  }

  It 'expands <inputComputers> into separate sorted targets' -ForEach @(
    @{ inputComputers = 'ALL_DOMAIN_SERVERS,WX1'; expected = @('DC01', 'DC02', 'TERMINAL-SRV', 'WX1') }
    @{ inputComputers = 'ALL_DOMAIN_SERVERS'; expected = @('DC01', 'DC02', 'TERMINAL-SRV') }
    @{ inputComputers = 'ALL_DOMAIN_SERVERS,WX1,APP01'; expected = @('APP01', 'DC01', 'DC02', 'TERMINAL-SRV', 'WX1') }
  ) {
    $Computers = @($inputComputers)
    $ExcludeServers = @('EXCLUDED')
    . $selectTargets

    $targets.Count | Should -Be $expected.Count
    for ($i = 0; $i -lt $expected.Count; $i++) {
      $targets[$i] | Should -BeExactly $expected[$i]
    }
  }
}
