# HostRequirement: All

if (-not (Get-Command -Name 'Get-ServiceVendors' -CommandType Function -ErrorAction SilentlyContinue)) {
  . (Join-Path -Path $PSScriptRoot -ChildPath 'helper-regarding-service-and-executable-resolution.ps1')
}

function HealthTest-Services {
<#
Description: Reviews service operational health, including auto-start services that are not running, abnormal service exit codes, and broken service payload paths.
AppliesTo: All
Scope: Computer
Category: Configuration Hygiene & Best Practices
Impact: High(Time)
Tags: Essential
Uses: Win32_Service, Get-ServiceVendors.
#>
  $hadIssue = $false

  function Get-ServiceExitCodeMessage {
      param([int]$ExitCode)

      $known = $null
      switch ($ExitCode) {
          0    { $known = 'The operation completed successfully.'; break }
          1077 { $known = 'No attempts to start the service have been made since the last boot.'; break }
          1    { $known = 'Incorrect function.'; break }
          2    { $known = 'The system cannot find the file specified.'; break }
          3    { $known = 'The system cannot find the path specified.'; break }
          5    { $known = 'Access is denied.'; break }
          13   { $known = 'The data is invalid.'; break }
          14   { $known = 'Not enough storage is available to complete this operation.'; break }
          87   { $known = 'The parameter is incorrect.'; break }
          1053 { $known = 'The service did not respond to the start or control request in a timely fashion.'; break }
          1058 { $known = 'The service cannot be started because it is disabled or has no enabled devices associated with it.'; break }
          1067 { $known = 'The process terminated unexpectedly.'; break }
          1068 { $known = 'A dependency service or group failed to start.'; break }
          1075 { $known = 'The dependency service does not exist or has been marked for deletion.'; break }
          1114 { $known = 'A dynamic link library (DLL) initialization routine failed.'; break }
      }

      if ($known) { return $known }

      try {
          $msg = (New-Object ComponentModel.Win32Exception ([int]$ExitCode)).Message
          if (-not [string]::IsNullOrWhiteSpace($msg)) {
              return $msg
          }
      } catch {}

      "Unknown Windows service exit code."
  }

    <#
    SERVICES_THAT_ARE_OFTEN_STOPPED

    edgeupdate: Microsoft Edge Update Service
    InventorySvc: Inventory and Compatibility Appraisal service
    MapsBroker: Downloaded Maps Manager
    sppsvc: Software Protection
    gupdate: Google Update Service
    dmwappushservice: Device Management Wireless Application Protocol (WAP) Push message Routing Service
    gpsvc: Group Policy Client
    AppXSvc: AppX Deployment Service (for installing/updating .appx Microsoft Store apps)
    TrustedInstaller: windows updates service
    #>
    $SERVICES_THAT_ARE_OFTEN_STOPPED=@('edgeupdate', 'InventorySvc', 'MapsBroker', 'sppsvc',
        'gupdate', 'dmwappushservice', 'RemoteRegistry', 'StateRepository', 'gpsvc', 'AppXSvc',
        'TrustedInstaller')
    # The regex below is more powerful but more difficult to update correctly.
    $SERVICES_THAT_ARE_OFTEN_STOPPED_REGEX = '^(GoogleUpdaterInternalService[0-9.]+|GoogleUpdaterService[0-9.]+)$'

    try {
        $services = @(Get-ServiceVendors -SkipVendorLookup)
        if (-not $services.Count) { throw 'The service inventory is empty.' }
    } catch {
        Write-Warning "[FAILURE] Could not inspect Windows services: $($_.Exception.Message)"
        return
    }

    foreach ($service in $services) {
        $name = $service.ServiceName
        $autoStopped = $service.StartMode -eq 'Auto' -and $service.State -ne 'Running'
        if (-not $autoStopped -and -not $service.PathIssue) { continue }

        $hadIssue = $true
        $exitCode = $service.ExitCode
        $exitMeaning = Get-ServiceExitCodeMessage $exitCode
        $details = "Display name: $($service.DisplayName), StartMode=$($service.StartMode), DelayedAutoStart=$($service.DelayedAutoStart), State=$($service.State), last ExitCode=$exitCode($exitMeaning)."

        if ($service.PathIssue) {
            $level = 'WARNING'
            if ($service.PathIssue -eq 'MissingFile') {
                if ($service.State -eq 'Running' -or $service.StartMode -eq 'Auto') {
                    $level = 'FAILURE'
                } elseif ($service.StartMode -eq 'Disabled') {
                    $level = 'NOTICE'
                }
            }
            # A lookup problem must not hide an independent startup failure.
            if ($autoStopped -and $exitCode -notin 0,1077) { $level = 'FAILURE' }
            Write-Warning "[$level] Service '$name' $($service.PathIssue) - $($service.ExceptionsThrown)`n$details"
        } elseif ($exitCode -notin 0,1077) {
            Write-Warning "[FAILURE] Service '$name' which is set to automatically start is not running; alarmingly its last execution terminated abnormally: ExitCode=$exitCode($exitMeaning).`n$details"
        } elseif ($name -in $SERVICES_THAT_ARE_OFTEN_STOPPED -or $name -match $SERVICES_THAT_ARE_OFTEN_STOPPED_REGEX) {
            Write-Warning "[INFO] Service '$name' is often stopped and has no abnormal exit code.`n$details"
        } else {
            Write-Warning "[NOTICE] Service '$name' which is set to automatically start, is not running, but its last execution terminated with ExitCode=$exitCode($exitMeaning).`n$details"
        }
    }

    if (-not $hadIssue) {
        Write-Warning "[PASS] Services healthy: all auto-start services are running and service payload paths resolved."
    }
}

if ($MyInvocation.InvocationName -ne '.') {
  HealthTest-Services
}
