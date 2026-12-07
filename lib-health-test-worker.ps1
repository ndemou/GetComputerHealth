function Stop-HealthTestWorker {
  param([hashtable]$Worker)

  if ($null -eq $Worker['Runspace']) { return }

  $runspace = $Worker.Runspace
  $processInstance = $Worker.ProcessInstance
  $Worker.Runspace = $null
  $Worker.ProcessInstance = $null

  # Closing asynchronously keeps the caller from waiting for a blocked test.
  try {
    $runspace.CloseAsync()
    $process = $processInstance.Process
    if ($null -ne $process -and -not $process.HasExited) {
      try {
        $process.Kill()
      }
      catch [System.InvalidOperationException] {
        if (-not $process.HasExited) { throw }
      }
    }
  }
  finally {
    $processInstance.Dispose()
  }
}

function Invoke-TimedHealthTest {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][hashtable]$Worker,
    [Parameter(Mandatory)][string]$Target,
    [switch]$Slow,
    [timespan]$Timeout,
    [string]$Domain
  )

  if (-not $PSBoundParameters.ContainsKey('Timeout')) {
    $minutes = if ($Slow) { 15 } else { 5 }
    $Timeout = [timespan]::FromMinutes($minutes)
  }
  $timeoutMessage = "Health test '$Target' timed out after $($Timeout.TotalMinutes) minutes."
  $command = {
    param($Initialization, $LogConfig, $TestTarget, $TestDomain)

    if ($Initialization) {
      $ErrorActionPreference = 'Stop'
      Set-Location -LiteralPath $Initialization.Location
      foreach ($entry in $Initialization.Variables.GetEnumerator()) {
        Set-Variable -Name $entry.Key -Value $entry.Value
      }
      $global:GchData = $Initialization.GchData
      if ($global:GchData) {
        $global:GchData.GetCurrentDomain = if ($global:GchData.GetCurrentDomain) {
          [System.DirectoryServices.ActiveDirectory.Domain]::GetCurrentDomain()
        }
      }
      # Keep logging settings in one scope across function and script tests.
      New-Module -ScriptBlock {
        param($Path)
        . $Path
      } -ArgumentList $Initialization.LogLibrary | Import-Module -DisableNameChecking
      foreach ($sourcePath in $Initialization.Sources) {
        . $sourcePath
      }
    }

    Set-LogConfig -SuppressedSignatures $LogConfig.SuppressedSignatures -OutputConsoleMessages $LogConfig.OutputConsoleMessages -HideStr $LogConfig.HideStr
    & {
      $ErrorActionPreference = 'Stop'
      $WarningPreference = 'Continue'
      if ($TestDomain) {
        & $TestTarget -Domain $TestDomain 3>&1
      }
      else {
        & $TestTarget 3>&1
      }
    }
  }
  $result = Invoke-HealthWorker -Worker $Worker -Command $command -Arguments @((Get-LogConfig), $Target, $Domain) -Timeout $Timeout -TimeoutMessage $timeoutMessage
  # Restore the warning type that the finding parser uses after remoting.
  foreach ($item in $result) {
    if ($item.PSObject.TypeNames -contains 'Deserialized.System.Management.Automation.WarningRecord') {
      [System.Management.Automation.WarningRecord]::new([string]$item.InformationalRecord_Message)
    }
    else {
      $item
    }
  }
}

function Invoke-HealthWorker {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][hashtable]$Worker,
    [Parameter(Mandatory)][scriptblock]$Command,
    [object[]]$Arguments,
    [Parameter(Mandatory)][timespan]$Timeout,
    [Parameter(Mandatory)][string]$TimeoutMessage
  )

  $timer = [System.Diagnostics.Stopwatch]::StartNew()
  $pipeline = [powershell]::Create()
  $invocation = $null
  $initialize = $null
  try {
    if ($null -eq $Worker['Runspace']) {
      $Worker.ProcessInstance = New-Object System.Management.Automation.Runspaces.PowerShellProcessInstance
      $Worker.Runspace = [runspacefactory]::CreateOutOfProcessRunspace($null, $Worker.ProcessInstance)
      $Worker.Runspace.OpenAsync()
      while ($Worker.Runspace.RunspaceStateInfo.State -eq 'Opening' -and $timer.Elapsed -lt $Timeout) {
        Start-Sleep -Milliseconds 20
      }
      if ($Worker.Runspace.RunspaceStateInfo.State -eq 'Opening') {
        throw [System.TimeoutException]::new($TimeoutMessage)
      }
      if ($Worker.Runspace.RunspaceStateInfo.State -ne 'Opened') {
        throw "Could not open the health check worker: $($Worker.Runspace.RunspaceStateInfo.Reason)"
      }
      $initialize = $Worker['Context']
    }

    $pipeline.Runspace = $Worker.Runspace
    [void]$pipeline.AddScript($Command.ToString(), $false)
    if ($Worker.ContainsKey('Context')) {
      [void]$pipeline.AddArgument($initialize)
    }
    foreach ($argument in $Arguments) {
      [void]$pipeline.AddArgument($argument)
    }
    $invocation = $pipeline.BeginInvoke()
    $remaining = [Math]::Max(0, [int]($Timeout.TotalMilliseconds - $timer.ElapsedMilliseconds))
    if (-not $invocation.AsyncWaitHandle.WaitOne($remaining)) {
      [void]$pipeline.BeginStop($null, $null)
      throw [System.TimeoutException]::new($TimeoutMessage)
    }

    $result = $pipeline.EndInvoke($invocation)
    foreach ($record in $pipeline.Streams.Error) { Write-Error -ErrorRecord $record -ErrorAction Continue }
    foreach ($record in $pipeline.Streams.Information) { $PSCmdlet.WriteInformation($record) }
    $result
  }
  catch [System.TimeoutException] {
    Stop-HealthTestWorker -Worker $Worker
    throw
  }
  catch {
    if ($initialize -or ($null -ne $Worker['Runspace'] -and $Worker.Runspace.RunspaceStateInfo.State -ne 'Opened')) {
      Stop-HealthTestWorker -Worker $Worker
    }
    $remoteException = $_.Exception.InnerException
    if ($remoteException -is [System.Management.Automation.RemoteException]) {
      $PSCmdlet.ThrowTerminatingError($remoteException.ErrorRecord)
    }
    throw
  }
  finally {
    if ($null -eq $invocation -or $invocation.IsCompleted) {
      $pipeline.Dispose()
    }
  }
}
