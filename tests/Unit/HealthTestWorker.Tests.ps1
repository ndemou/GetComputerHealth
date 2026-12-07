Describe 'Health test worker deadlines' {
  BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $logLibrary = Join-Path $repoRoot 'lib-write-log-objects.ps1'
    . $logLibrary
    . (Join-Path $repoRoot 'lib-health-test-worker.ps1')
    Set-LogConfig -OutputConsoleMessages $false

    $fixture = Join-Path $TestDrive 'worker-fixture.ps1'
    @'
function HealthTest-WorkerReady {
  Write-Warning "[PASS] Worker ready for $($global:GchData.IpsOfAllDcs[0])"
}
function HealthTest-WorkerBlocked {
  Write-Warning '[PASS] Partial result from blocked test'
  [System.Threading.Thread]::Sleep(45000)
}
'@ | Set-Content -LiteralPath $fixture -Encoding ASCII
    $worker = @{
      Context = @{
        Sources = @($fixture)
        LogLibrary = $logLibrary
        Location = $TestDrive
        Variables = @{}
        GchData = [pscustomobject]@{ GetCurrentDomain = $false; IpsOfAllDcs = @('192.0.2.1') }
      }
    }
  }

  AfterAll {
    Stop-HealthTestWorker -Worker $worker
  }

  It 'stops a blocked test at its deadline and runs the next test in a replacement worker' {
    $first = Invoke-TimedHealthTest -Worker $worker -Target 'HealthTest-WorkerReady' -Timeout '00:00:20'
    $first | Should -BeOfType ([System.Management.Automation.WarningRecord])
    $first.Message | Should -Be '[PASS] Worker ready for 192.0.2.1'
    $oldProcess = $worker.ProcessInstance.Process

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    { Invoke-TimedHealthTest -Worker $worker -Target 'HealthTest-WorkerBlocked' -Timeout '00:00:01' } |
      Should -Throw "Health test 'HealthTest-WorkerBlocked' timed out*"
    $timer.Elapsed.TotalSeconds | Should -BeLessThan 15
    $oldProcess.WaitForExit(5000) | Should -BeTrue

    $next = Invoke-TimedHealthTest -Worker $worker -Target 'HealthTest-WorkerReady' -Timeout '00:00:20'
    $next.Message | Should -Be $first.Message
  }
}
