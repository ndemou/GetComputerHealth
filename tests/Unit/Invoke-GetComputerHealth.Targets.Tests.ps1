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

    . (Join-Path $PSScriptRoot '..\..\lib-write-log-objects.ps1')
    $discovery = $ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq 'Get-DomainServers' }
    . ([scriptblock]::Create($discovery.Extent.Text))
  }

  It 'expands <inputComputers> into separate sorted targets' -ForEach @(
    @{ inputComputers = 'ALL_DOMAIN_SERVERS,WX1'; expected = @('DC01', 'DC02', 'TERMINAL-SRV', 'WX1') }
    @{ inputComputers = 'ALL_DOMAIN_SERVERS'; expected = @('DC01', 'DC02', 'TERMINAL-SRV') }
    @{ inputComputers = 'ALL_DOMAIN_SERVERS,WX1,APP01'; expected = @('APP01', 'DC01', 'DC02', 'TERMINAL-SRV', 'WX1') }
  ) {
    Mock Get-DomainServers { 'DC02.example.test', 'DC01.example.test', 'TERMINAL-SRV.example.test', 'EXCLUDED.example.test' }
    $Computers = @($inputComputers)
    $ExcludeServers = @('EXCLUDED')
    . $selectTargets

    $all_messages.Count | Should -Be 0
    $targets.Count | Should -Be $expected.Count
    for ($i = 0; $i -lt $expected.Count; $i++) {
      $targets[$i] | Should -BeExactly $expected[$i]
    }
  }

  It 'reports a discovery error and keeps the explicit target' {
    Mock Get-DomainServers { throw 'LDAP search failed' }
    $Computers = 'ALL_DOMAIN_SERVERS,WX1'
    . $selectTargets

    $targets | Should -Be 'WX1'
    $all_messages.Count | Should -Be 1
    $all_messages[0].Level | Should -Be 'failure'
    $all_messages[0].Emitter | Should -Be 'DomainDiscovery'
    $all_messages[0].Comment | Should -Match 'LDAP search failed'
  }

  It 'leaves a reportable failure even when the query returns no servers and no targets remain' {
    Mock Get-DomainServers {}
    $Computers = 'ALL_DOMAIN_SERVERS'
    . $selectTargets

    $targets.Count | Should -Be 0
    $all_messages.Count | Should -Be 1
    $all_messages[0].Level | Should -Be 'failure'
    $all_messages[0].Comment | Should -Match 'no servers'
  }

  It 'treats deliberate exclusion of every server as information' {
    Mock Get-DomainServers { 'DC01.example.test' }
    $Computers = 'ALL_DOMAIN_SERVERS'
    $ExcludeServers = @('DC01')
    . $selectTargets

    $targets.Count | Should -Be 0
    $all_messages.Count | Should -Be 1
    $all_messages[0].Level | Should -Be 'info'
  }

  It 'propagates DNS errors to the wrapper' {
    Mock Resolve-DnsName { throw 'Simulated DNS failure' }
    { Get-DomainServers -Domain 'example.test' } | Should -Throw '*Simulated DNS failure*'
  }

  It 'rejects a missing domain before calling DNS' {
    { Get-DomainServers -Domain '' } | Should -Throw '*No domain detected*'
  }
}
