<#
.SYNOPSIS
Runs a suite of built-in and optional custom "HealthTest-*" checks and reports their findings; can also whitelist/suppress expected messages by signature.

.DESCRIPTION
Executes many health-test functions (named `HealthTest-*`) and emits their results either as structured objects (`-OutputObjects`) and/or as colorized console messages (`-OutputConsoleMessages`), with optional filtering via `-Hide`.

Supports:
- Listing available built-in tests (`-ListAllBuiltInTests`).
- Running only selected tests (`-OnlyTheseTests`) and/or skipping specific tests (`-ExcludeTests`).
- Running the separately guarded state-changing built-in tests only when `-IReallyWantToRunTestsThatChangeState` is supplied.
- Running custom tests by executing `.ps1` files directly. `-IncludeTestsFromFolder` remains as a deprecated compatibility parameter that selects which custom scripts to run.
- Enforcing a five-minute deadline per health test, extended to 15 minutes for high time impact. The runner reports a failure for a timed-out test and continues.
- Suppressing expected notices/warnings/failures by 8-hex "signature" hashes, either temporarily for the current run (`-WhitelistSigs`) or by appending a permanent suppression entry (`-AddWhitelisting`) to a suppression file.
- Requiring specific findings from selected tests. If a required signature is not emitted when that test runs, a failure is emitted. Required findings are stored in `.\config\required_findings.psd1` and can be updated with `-SetAsRequired`.


When `-OutputObjects` is used, each emitted log object includes these fields:
- `TimeUtc` (UTC timestamp for the message; intended for cross-machine sorting/aggregation and report export as UTC)
- `Computer`, `Level`, `Message`, `Hash`, `Suppressed`, `Comment`, `Emitter`

Notable side effects:
- When custom tests are selected, the `.ps1` files are executed directly.
- Default built-in tests do not intentionally modify system configuration or the application data they inspect. Diagnostic queries may generate traffic, update caches or logs, and activate services on demand.
- For normal runs, tests under `health-tests\HealthTests-that-do-change-state` are loaded and run only with `-IReallyWantToRunTestsThatChangeState`. Listing mode loads their definitions without executing them; direct script execution bypasses this runner's guard.
- The runner writes its own policy-baseline, suppression, and repeat-observation files as needed.
- Custom tests may perform read/write operations depending on their implementation.

Idempotency:
- `-AddWhitelisting` is append-only (not strictly idempotent): repeated runs add additional lines; last matching line "wins" when loading suppressions.
- `-SetAsRequired` updates or creates a single required-finding entry for the specified test/signature pair.

Dependencies & execution context:
- Requires elevation for normal runs and suppression/required-finding updates, unless `-RunWithoutElevation` is supplied. Listing tests does not require elevation.
- Relies on companion scripts: `lib-write-log-objects.ps1` and the modules/helpers under `health-tests`.
- Uses a suppression config file at `.\config\Get-ComputerHealth.sigs-to-suppress.txt`.
- Uses a required-findings config file at `.\config\required_findings.psd1`.

.PARAMETER RunWithoutElevation
(Parameter sets: Run, AddWhitelist, SetRequired, List) Bypasses the normal elevation requirement. Default behavior still requires running as Administrator.

.PARAMETER OutputConsoleMessages
(Parameter set: Run) If set, writes colorized log/messages to the console while executing tests.

.PARAMETER OutputObjects
(Parameter set: Run) If set, outputs structured objects produced by the health tests to the pipeline.

.PARAMETER Hide
(Parameter set: Run) Message visibility filter. String containing only letters from `DIPNWFSC`.
Default: empty (show all). Typical value: `DIP`
  D = hide Debug messages
  I = hide Info messages
  P = hide Pass messages
  N = hide Notice messages
  W = hide Warning messages
  F = hide Failure messages
  S = hide Suppressed messages
  C = hide Comments (messages still print, but without their Comment lines)

.PARAMETER WhitelistSigs
(Parameter set: Run) One or more 8-hex signatures to suppress for this run only (merged into the loaded suppression set).

.PARAMETER OnlyTheseTests
(Parameter set: Run) One or more built-in function names and/or custom `.ps1` script names/paths to execute (treated as a list; values may be space/comma separated). When provided, only these tests are invoked.

.PARAMETER ExcludeTests
(Parameter set: Run) One or more function names to skip (treated as a list; values may be space/comma separated).

.PARAMETER IReallyWantToRunTestsThatChangeState
(Parameter set: Run) Loads and runs the separately guarded built-in tests that may make limited computer-state changes. Without this explicit switch, those tests are not loaded and cannot be selected by name.

.PARAMETER IncludeTestsFromFolder
(Parameter set: Run) Deprecated compatibility parameter. Path to a folder containing custom `.ps1` scripts (or a single `.ps1` path). Matching files are executed directly.

.PARAMETER SkipSlowTests
(Parameter set: Run) Skips health tests that have high time impact (`Impact: ... High(Time)` in their help block).

.PARAMETER DebugSkipSlowTests
(Parameter set: Run) Alias for `-SkipSlowTests` (kept for backward compatibility).

.PARAMETER SkipPolicyTests
(Parameter set: Run) Skips health tests tagged as policy inventory tests (`Tags: Policy` in their help block), such as `HealthTest-ListInstalledPrograms`.

.PARAMETER SkipNonEssentialTests
(Parameter set: Run) Runs only tests whose help block includes `Tags: Essential`. Alias: `-Quick`.

.PARAMETER DontAutosetPolicy
(Parameter set: Run) Disables first-run auto-baselining for policy tests (`Tags: Policy`, e.g. `HealthTest-ListInstalledPrograms`). By default, first run auto-suppresses emitted `[NOTICE]`/`[WARNING]` findings for each policy test and records a marker in the suppression file. The marker includes the policy baseline version from the test help block (`Policy baseline version: N`, default 0) so a rewritten list test can establish a fresh baseline when the version is intentionally increased. Legacy markers without a baseline value are treated as baseline version 1.

.PARAMETER IpsOfAllDcs
(Parameter set: Run) Optional list of Domain Controller IP addresses passed in by the orchestrator. Stored in `$Global:GchData.IpsOfAllDcs` for health tests that need it.

.PARAMETER DoNothing
(Parameter set: Run) Initializes the runner, checks elevation, and then returns before invoking health tests. It still reads configuration, discovers host capabilities, and loads applicable test definitions.

.PARAMETER PrettifyWriteWarning
(Parameter set: PrettifyWarning) Formats warning-like input as console health messages without running tests. Alias: `-Prettify`.

.PARAMETER InputObject
(Parameter set: PrettifyWarning) Warning-like values to format, supplied directly or through the pipeline.

.PARAMETER AddWhitelisting
(Parameter set: AddWhitelist) Appends a suppression entry for a specific signature to the suppression file and exits (does not run health tests).

.PARAMETER SetAsRequired
(Parameter set: SetRequired) Adds or updates a required-finding entry in `.\config\required_findings.psd1` and exits (does not run health tests).

.PARAMETER ComputerName
(Parameter sets: AddWhitelist, SetRequired; Mandatory) Target computer name for the change. Must match the current computer `$env:COMPUTERNAME`.

.PARAMETER Signature
(Parameter sets: AddWhitelist, SetRequired; Mandatory) 8-hex signature to suppress or require (case-insensitive). Alias: `-Sig`.

.PARAMETER Test
(Parameter set: SetRequired; Mandatory) Health test name that must emit the required signature. You can use the short test name (for example `ListListeningPorts`) or the full function name (`HealthTest-ListListeningPorts`).

.PARAMETER Comment
(Parameter sets: AddWhitelist, SetRequired) Optional free text. For `-AddWhitelisting`, it is appended to the suppression line (non-ASCII characters are replaced with `?`). For `-SetAsRequired`, it becomes the stored description and the emitted failure message when the required signature is missing.

.PARAMETER Until
(Parameter set: AddWhitelist) Optional expiry date for the suppression entry in `yyyy-MM-dd` format. After this date passes, the entry is treated as expired when loading.

.PARAMETER ListAllBuiltInTests
(Parameter set: List; Mandatory) Lists all built-in `HealthTest-*` functions, including the separately guarded state-changing tests, with their description text and exits.

.EXAMPLE
# Run all applicable built-in tests; show console output but hide Debug/Info/Pass; also return objects:
$out = .\Get-ComputerHealth.ps1 -OutputConsoleMessages -OutputObjects -Hide DIP
$out | Out-GridView

.EXAMPLE
# List available built-in tests (name + synopsis):
.\Get-ComputerHealth.ps1 -ListAllBuiltInTests

.EXAMPLE
# Run only a small subset of tests by name:
.\Get-ComputerHealth.ps1 -OutputConsoleMessages -OnlyTheseTests HealthTest-PendingReboot,HealthTest-DisksHaveFreeSpace

.EXAMPLE
# Also load and run the highly safe state-changing tests such as gpupdate and DCDIAG:
.\Get-ComputerHealth.ps1 -OutputConsoleMessages -IReallyWantToRunTestsThatChangeState

.EXAMPLE
# Temporarily suppress specific signatures just for this run:
.\Get-ComputerHealth.ps1 -OutputConsoleMessages -WhitelistSigs 1a2b3c4d,deadbeef

.EXAMPLE
# Permanently suppress a known-expected signature on this computer (optionally with expiry):
.\Get-ComputerHealth.ps1 -AddWhitelisting -ComputerName CONTOSO-SRV01 -Signature 1a2b3c4d -Comment "Known baseline deviation" -Until 2026-12-31

.EXAMPLE
# Mark a finding as required for a health test on this computer:
.\Get-ComputerHealth.ps1 -SetAsRequired -ComputerName CONTOSO-SRV01 -Test ListListeningPorts -Signature bfc162fa -Comment "Port 443(IIS) should be listening but is not"

.NOTES
- Elevation is enforced for normal runs, whitelisting operations, and required-finding updates.
- `-RunWithoutElevation` bypasses the elevation guard; some health tests may still fail or produce incomplete results when run non-elevated.
- Permanent suppression file: `.\config\Get-ComputerHealth.sigs-to-suppress.txt`.
- Required findings file: `.\config\required_findings.psd1`.
- Custom tests: scripts may execute arbitrary code when run.
- State-changing built-ins: guarded by `-IReallyWantToRunTestsThatChangeState` and stored separately under `health-tests\HealthTests-that-do-change-state`.
#>

[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
  [Parameter(ParameterSetName = 'PrettifyWarning')]
  [Alias('Prettify')]
  [switch]$PrettifyWriteWarning,

  [Parameter(ParameterSetName = 'PrettifyWarning', ValueFromPipeline = $true)]
  [AllowNull()]
  [object]$InputObject,

  # ----------------------------
  # Normal run (execute tests)
  # ----------------------------
  [Parameter(ParameterSetName = 'Run')]
  [switch]$OutputConsoleMessages,

  [Parameter(ParameterSetName = 'Run')]
  [switch]$OutputObjects,

  [Parameter(ParameterSetName = 'Run')]
  [ValidatePattern('(?i)^[DIPNWFSC]*$')]
  [string]$Hide = '',

  [Parameter(ParameterSetName = 'Run')]
  [Alias('SuppressSigs')]
  [string[]]$WhitelistSigs = @(),

  [Parameter(ParameterSetName = 'Run')]
  [string[]]$OnlyTheseTests = @(),

  [Parameter(ParameterSetName = 'Run')]
  [string[]]$ExcludeTests = @(),

  [Parameter(ParameterSetName = 'Run', DontShow = $true)]
  [switch]$DeferDfsrBacklog,

  [Parameter(ParameterSetName = 'Run', DontShow = $true)]
  [string]$DfsrBacklogDomain,

  [Parameter(ParameterSetName = 'Run')]
  [switch]$IReallyWantToRunTestsThatChangeState,

  [Parameter(ParameterSetName = 'Run')]
  [string]$IncludeTestsFromFolder,

  [Parameter(ParameterSetName = 'Run')]
  [Alias('DebugSkipSlowTests')]
  [switch]$SkipSlowTests,

  [Parameter(ParameterSetName = 'Run')]
  [switch]$SkipPolicyTests,

  [Parameter(ParameterSetName = 'Run')]
  [Alias('Quick')]
  [switch]$SkipNonEssentialTests,

  [Parameter(ParameterSetName = 'Run')]
  [switch]$DontAutosetPolicy,

  [Parameter(ParameterSetName = 'Run')]
  [string[]]$IpsOfAllDcs = @(),

  [Parameter(ParameterSetName = 'Run')]
  [switch]$DoNothing,

  [Parameter(ParameterSetName = 'Run')]
  [Parameter(ParameterSetName = 'AddWhitelist')]
  [Parameter(ParameterSetName = 'SetRequired')]
  [Parameter(ParameterSetName = 'List')]
  [switch]$RunWithoutElevation,

  # ----------------------------
  # Add whitelisting entry
  # ----------------------------
  [Parameter(ParameterSetName = 'AddWhitelist', Mandatory)]
  [switch]$AddWhitelisting,

  [Parameter(ParameterSetName = 'SetRequired', Mandatory)]
  [switch]$SetAsRequired,

  [Parameter(ParameterSetName = 'AddWhitelist', Mandatory)]
  [Parameter(ParameterSetName = 'SetRequired', Mandatory)]
  [ValidateNotNullOrEmpty()]
  [string]$ComputerName,

  [Parameter(ParameterSetName = 'AddWhitelist', Mandatory)]
  [Parameter(ParameterSetName = 'SetRequired', Mandatory)]
  [Alias('Sig')]
  [ValidatePattern('^[0-9A-Fa-f]{8}$')]
  [string]$Signature,

  [Parameter(ParameterSetName = 'AddWhitelist')]
  [Parameter(ParameterSetName = 'SetRequired')]
  [string]$Comment,

  [Parameter(ParameterSetName = 'AddWhitelist')]
  [ValidatePattern('^\d{4}-\d{2}-\d{2}$')]
  [string]$Until,

  [Parameter(ParameterSetName = 'SetRequired', Mandatory)]
  [ValidateNotNullOrEmpty()]
  [string]$Test,

  # ----------------------------
  # List tests
  # ----------------------------
  [Parameter(ParameterSetName = 'List', Mandatory)]
  [switch]$ListAllBuiltInTests
)

$VERSION="9.1.1"

if ($null -ne $Hide) {
  $Hide = ([string]$Hide).ToUpperInvariant()
}


#region Generated from scripts/release/common-functions.ps1 - do not edit
# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Get-AdminReadDescriptor {
    # IU gets read access only behind the matching conditional Deny. Windows
    # includes deny-only group SIDs in Member_of for a Deny ACE.
    param([switch]$Directory)
    if ($Directory) {
        return [Security.AccessControl.RawSecurityDescriptor]::new(
            'O:BAD:P(XD;OICI;FRFX;;;IU;(!(Member_of {SID(BA)})))(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;CI;FRFX;;;IU)(A;OIIO;FR;;;IU)')
    }
    return [Security.AccessControl.RawSecurityDescriptor]::new(
        'O:BAD:P(XD;;FRFX;;;IU;(!(Member_of {SID(BA)})))(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;IU)')
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Test-AdminReadAcl {
    param([Security.AccessControl.RawSecurityDescriptor]$Descriptor, [switch]$Directory)
    $rules = $Descriptor.DiscretionaryAcl
    $expected = (Get-AdminReadDescriptor -Directory:$Directory).DiscretionaryAcl
    if ($null -eq $rules -or $rules.Count -ne $expected.Count) { return $false }

    # Compare binary ACEs including the condition, trustee, mask and propagation
    # flags. Allow order can vary. Only the inherited marker may differ.
    $remaining = [Collections.Generic.HashSet[Security.AccessControl.GenericAce]]::new()
    foreach ($rule in $expected) { [void]$remaining.Add($rule) }
    for ($i = 0; $i -lt $rules.Count; $i++) {
        $ace = $rules[$i].Copy()
        $ace.AceFlags = [int]$ace.AceFlags -band (-bnot [int][Security.AccessControl.AceFlags]::Inherited)
        if ($i -eq 0 -and -not $ace.Equals($expected[0])) { return $false }
        if (-not $remaining.Remove($ace)) { return $false }
    }
    return $true
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Format-FileAccessMask {
    param([int]$Mask, [switch]$Directory)
    # Generic access bits can survive on inherit-only ACEs such as CREATOR OWNER.
    # Only the file-specific and standard rights belong to FileSystemRights.
    $parts = @()
    if ($Mask -band [int]::MinValue) { $parts += 'GENERIC_READ' }
    if ($Mask -band 0x40000000) { $parts += 'GENERIC_WRITE' }
    if ($Mask -band 0x20000000) { $parts += 'GENERIC_EXECUTE' }
    if ($Mask -band 0x10000000) { $parts += 'GENERIC_ALL' }
    $fileBits = $Mask -band [int][Security.AccessControl.FileSystemRights]::FullControl
    if ($fileBits) {
        $rights = ([Security.AccessControl.FileSystemRights]$fileBits).ToString()
        if ($Directory) {
            $rights = $rights.Replace('AppendData','CreateDirectories').Replace('WriteData','CreateFiles').Replace('ReadData','ListDirectory')
        }
        $parts += $rights
    }
    $other = $Mask -band 0x0FFFFFFF -band (-bnot $fileBits)
    if ($other -or -not $parts.Count) { $parts += '0x{0:X8}' -f $other }
    return $parts -join ', '
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Test-ProtectedFilePath {
    <#
    .SYNOPSIS
    Checks that a local NTFS file and its ancestors are protected from untrusted changes.
    .PARAMETER Path
    Absolute drive path to an existing file of any type.
    .PARAMETER AdditionalTrustedSids
    Owners and writers to trust in addition to SYSTEM, Administrators and TrustedInstaller.
    .PARAMETER FailureReason
    Receives the reason for rejection.
    .PARAMETER AclFailurePath
    Receives the path with an untrusted owner or unsafe permissions.
    .PARAMETER Directory
    Check an existing directory and its ancestors instead of a file.
    .PARAMETER ForChildDirectory
    Check the parent for a directory repair or exclusive creation. Only a
    drive root has different rights in this role. Never validates the child.
    .PARAMETER VerifiedPaths
    Optional case-sensitive cache for one read-only pass on one computer.
    Start empty and discard it after installing or replacing files.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory=$true)]
        [AllowEmptyString()][AllowNull()][string]$Path,
        [string[]]$AdditionalTrustedSids = @(),
        [ref]$FailureReason,
        [ref]$AclFailurePath,
        [switch]$Directory,
        [switch]$ForChildDirectory,
        [Collections.Generic.HashSet[string]]$VerifiedPaths
    )

    $ErrorActionPreference = 'Stop'
    if ($FailureReason) { $FailureReason.Value = $null }
    if ($AclFailurePath) { $AclFailurePath.Value = $null }
    try {
        $trustedSids = @(
            'S-1-5-18'       # SYSTEM
            'S-1-5-32-544'   # Administrators
            'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' # TrustedInstaller
        )
        foreach ($sid in $AdditionalTrustedSids) {
            $trustedSids += [Security.Principal.SecurityIdentifier]::new($sid).Value
        }

        if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
            throw 'Use 64-bit PowerShell to avoid filesystem redirection.'
        }

        if ($Path -notmatch '^[A-Za-z]:\\' -or
            $Path.Substring(3) -match '[:/"<>|?*%\x00-\x1f]' -or
            [IO.Path]::GetFullPath($Path) -ne $Path) {
            throw "Invalid or unsupported file path: $Path"
        }

        $parts = @()
        if ($Path.Length -gt 3) { $parts = $Path.Substring(3).Split([char]'\') }
        foreach ($part in $parts) {
            if (-not $part -or $part -match '[. ]$') {
                throw "Noncanonical file path: $Path"
            }
        }

        $root = [IO.Path]::GetPathRoot($Path)
        # At a drive root, creating siblings cannot replace a directory we
        # validate separately. Never reuse that check for the root or a direct file.
        $aboveDirectory = $parts.Count -gt 1 -or ($Directory -and ($parts.Count -gt 0 -or $ForChildDirectory))
        $rootKey = if ($aboveDirectory) { "A|$root" } else { "D|$root" }
        if ($AdditionalTrustedSids) { $VerifiedPaths = $null }
        if ($null -eq $VerifiedPaths -or -not $VerifiedPaths.Contains($rootKey)) {
            $letter = $root.Substring(0,2)
            $volumes = @(Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter='$letter'")
            if ($volumes.Count -ne 1 -or $volumes[0].DriveType -ne 3 -or $volumes[0].FileSystem -ne 'NTFS') {
                throw "File must reside on a local fixed NTFS volume: $root"
            }

            if (-not ('ProtectedFilePathNative' -as [type])) {
                Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class ProtectedFilePathNative {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    private static extern uint QueryDosDeviceW(string name, StringBuilder target, int capacity);
    public static string GetTarget(string name) {
        var buffer = new StringBuilder(32768);
        if (QueryDosDeviceW(name, buffer, buffer.Capacity) == 0)
            throw new Win32Exception(Marshal.GetLastWin32Error());
        return buffer.ToString().Split('\0')[0];
    }
}
'@
            }

            $volumeId = $volumes[0].DeviceID
            if ($volumeId -notmatch '^\\\\\?\\Volume\{[0-9a-f-]{36}\}\\$') {
                throw "Cannot establish volume identity: $root"
            }

            $volumeName = $volumeId.Substring(4).TrimEnd([char]'\')
            $driveTarget = [ProtectedFilePathNative]::GetTarget($letter)
            $volumeTarget = [ProtectedFilePathNative]::GetTarget($volumeName)

            if ($driveTarget -ne $volumeTarget -or $driveTarget -notmatch '^\\Device\\HarddiskVolume\d+$') {
                throw "Redirected or substituted drive letter: $letter"
            }
        }

        [int]$readOnlyMask = [int]::MinValue -bor 0x201200A9

        $current = $root
        for ($i = 0; $i -le $parts.Count; $i++) {
            $isFile = -not $Directory -and $i -eq $parts.Count
            if ($i -gt 0) { $current = [IO.Path]::Combine($current,$parts[$i-1]) }
            $key = if ($isFile) { "F|$current" } elseif ($i -eq 0) { $rootKey } else { "D|$current" }
            if ($null -ne $VerifiedPaths -and $VerifiedPaths.Contains($key)) { continue }
            $attributes = [IO.File]::GetAttributes($current)

            if ($attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
                throw "Unsafe reparse point: $current"
            }
            if ($isFile -eq $attributes.HasFlag([IO.FileAttributes]::Directory)) {
                throw "Unexpected filesystem object type: $current"
            }

            # Use the filesystem provider on both Windows PowerShell and PowerShell 7.
            $acl = Get-Acl -LiteralPath ("Microsoft.PowerShell.Core\FileSystem::" + $current)
            $sd = [Security.AccessControl.RawSecurityDescriptor]::new(
                $acl.GetSecurityDescriptorBinaryForm(), 0
            )

            if ($null -eq $sd.Owner -or $sd.Owner.Value -notin $trustedSids) {
                if ($AclFailurePath) { $AclFailurePath.Value = $current }
                throw "Untrusted owner: '$current' (SID: $($sd.Owner.Value))"
            }
            if ($null -eq $sd.DiscretionaryAcl -or
                -not $sd.ControlFlags.HasFlag([Security.AccessControl.ControlFlags]::DiscretionaryAclPresent)) {
                throw "Missing or NULL DACL: $current"
            }

            $allowedMask = $readOnlyMask
            if ($i -eq 0 -and $aboveDirectory) { $allowedMask = $allowedMask -bor 0x6 }

            foreach ($ace in $sd.DiscretionaryAcl) {
                # Check the whole policy even if only an Interactive allow
                # survived, or a callback is marked inherit-only.
                if ($ace -is [Security.AccessControl.QualifiedAce] -and
                    ($ace.IsCallback -or ($ace.AceQualifier -eq 'AccessAllowed' -and
                     $ace.SecurityIdentifier.Value -eq 'S-1-5-4'))) {
                    if (-not (Test-AdminReadAcl -Descriptor $sd -Directory:(-not $isFile))) {
                        throw "Unrecognized conditional or Interactive permissions on '$current'."
                    }
                    break
                }
                if ($ace -isnot [Security.AccessControl.CommonAce]) {
                    throw "Unsupported ACL entry in '$current': $($ace.AceType)"
                }
                if ($ace.AceQualifier -eq 'AccessDenied') { continue }
                if ($ace.AceQualifier -ne 'AccessAllowed') {
                    throw "Unexpected ACL entry in '$current': $($ace.AceType)"
                }

                if ($ace.AceFlags.HasFlag([Security.AccessControl.AceFlags]::InheritOnly)) { continue }
                $sid = $ace.SecurityIdentifier.Value
                if ($sid -in $trustedSids) { continue }

                $unsafeRights = $ace.AccessMask -band (-bnot $allowedMask)
                if ($unsafeRights) {
                    if ($AclFailurePath) { $AclFailurePath.Value = $current }
                    $rights = Format-FileAccessMask $unsafeRights -Directory:(-not $isFile)
                    throw "Unsafe permissions on '$current': SID=$sid, Rights=$rights"
                }
            }

            Write-Verbose "Protected: $current"
            if ($null -ne $VerifiedPaths) { [void]$VerifiedPaths.Add($key) }
        }
        return $true
    } catch {
        if ($FailureReason) { $FailureReason.Value = $_.Exception.Message }
        Write-Verbose "Protection check failed: $($_.Exception.Message)"
        return $false
    }
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Assert-ProtectedFilePath {
    <#
    .SYNOPSIS
    Stops before using a file or directory with an unsafe path.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Directory,
        [Collections.Generic.HashSet[string]]$VerifiedPaths,
        [switch]$ForChildDirectory
    )
    $reason = $null
    if (-not (Test-ProtectedFilePath -Path $Path -Directory:$Directory -ForChildDirectory:$ForChildDirectory -VerifiedPaths $VerifiedPaths -FailureReason ([ref]$reason))) {
        throw "Cannot use '$Path'. $reason"
    }
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Test-PrivilegedProcess {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return $id.IsSystem -or [Security.Principal.WindowsPrincipal]::new($id).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Assert-HealthScriptPath {
    # Never accept a command-line opt-out when actually running elevated.
    param([Parameter(Mandatory)][string]$Path, [switch]$Directory)
    if ($null -ne $healthVerifiedPaths) {
        Assert-ProtectedFilePath -Path $Path -Directory:$Directory -VerifiedPaths $healthVerifiedPaths
    }
}
#endregion Generated functions

$healthVerifiedPaths = $null
if (Test-PrivilegedProcess) {
  $healthVerifiedPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  Assert-HealthScriptPath $PSCommandPath
}

$SCRIPT_BIN_DIR = (Resolve-Path -LiteralPath $PSScriptRoot).Path
$ROOT_DIR = Split-Path -Parent $SCRIPT_BIN_DIR
$CONFIG_DIR = Join-Path $ROOT_DIR 'config'

#------------------------------------------
# Configuration
#

$script:Config = [pscustomobject]@{
  SuppressSignaturesPath = Join-Path $CONFIG_DIR 'Get-ComputerHealth.sigs-to-suppress.txt'
  RequiredFindingsPath = Join-Path $CONFIG_DIR 'required_findings.psd1'
  DefaultCustomTestsPath = Join-Path $CONFIG_DIR 'Custom-HealthTests'
  RepeatSuppressionPath = Join-Path $ROOT_DIR 'state\suppress_repeats.json'
}

#------------------------------------------
# Dot source libraries of functions
#
$healthTestLogLibrary = Join-Path $PSScriptRoot 'lib-write-log-objects.ps1'
$healthTestHelpers = Join-Path $PSScriptRoot 'health-tests\helpers-for-healthtests.ps1'
$healthTestSources = @($healthTestHelpers)
foreach ($library in $healthTestLogLibrary, $healthTestHelpers, (Join-Path $PSScriptRoot 'lib-suppress-repeats.ps1'), (Join-Path $PSScriptRoot 'lib-health-test-worker.ps1')) {
  Assert-HealthScriptPath $library
}
# Tests dot-source these helpers again inside worker runspaces.
if ($null -ne $healthVerifiedPaths) {
  $helpersDir = Join-Path $PSScriptRoot 'health-tests'
  foreach ($helper in Get-ChildItem -LiteralPath $helpersDir -Filter 'helper*.ps1' -File -Force -ErrorAction Stop) {
    Assert-HealthScriptPath $helper.FullName
  }
}
. $healthTestLogLibrary
. $healthTestHelpers
. (Join-Path -Path $PSScriptRoot -ChildPath 'lib-suppress-repeats.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'lib-health-test-worker.ps1')

#------------------------------------------
# Helper functions specific to this script except tests
#
function Add-AsciiLine {
  # Append a line to an ASCII file (replaces non ASCII chars with ?)
  param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$Line
  )
  # Replace non-ASCII chars (anything > 0x7F) with '?'
  $safeLine = ($Line -replace '[^\u0000-\u007F]', '?')
  # Append using ASCII encoding
  Add-Content -LiteralPath $Path -Value $safeLine -Encoding ASCII
}

function Get-RequiredFindingConfigKeys {
  [CmdletBinding()]
  param($Config)

  if ($null -eq $Config) {
    return @()
  }

  if ($Config -is [System.Collections.IDictionary]) {
    return @($Config.Keys)
  }

  return @($Config.PSObject.Properties.Name)
}

function Test-RequiredFindingConfigKey {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$Config,
    [Parameter(Mandatory)][string]$Key
  )

  if ($Config -is [System.Collections.IDictionary]) {
    return $Config.Contains($Key)
  }

  return ($Config.PSObject.Properties[$Key] -ne $null)
}

function Get-RequiredFindingConfigValue {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$Config,
    [Parameter(Mandatory)][string]$Key
  )

  if ($Config -is [System.Collections.IDictionary]) {
    return $Config[$Key]
  }

  return $Config.$Key
}

function Normalize-RequiredFindingTestName {
  [CmdletBinding()]
  param(
    [AllowEmptyString()][string]$TestName
  )

  $normalized = [string]$TestName
  if ([string]::IsNullOrWhiteSpace($normalized)) {
    return ''
  }

  $normalized = $normalized.Trim()
  if ($normalized -match '^(?i)HealthTest-(.+)$') {
    $normalized = $Matches[1]
  }

  return $normalized.Trim()
}

function Convert-RequiredFindingEntryToHashtable {
  [CmdletBinding()]
  param(
    $Entry
  )

  $description = ''
  if (($null -ne $Entry) -and (Test-RequiredFindingConfigKey -Config $Entry -Key 'Description')) {
    $description = [string](Get-RequiredFindingConfigValue -Config $Entry -Key 'Description')
  }

  $timestamp = $null
  if (($null -ne $Entry) -and (Test-RequiredFindingConfigKey -Config $Entry -Key 'Ts')) {
    $timestampValue = Get-RequiredFindingConfigValue -Config $Entry -Key 'Ts'
    if ($timestampValue -is [datetime]) {
      $timestamp = [datetime]$timestampValue
    }
    elseif ($null -ne $timestampValue) {
      $parsedTimestamp = [datetime]::MinValue
      if ([datetime]::TryParse([string]$timestampValue, [ref]$parsedTimestamp)) {
        $timestamp = $parsedTimestamp
      }
    }
  }

  $user = ''
  if (($null -ne $Entry) -and (Test-RequiredFindingConfigKey -Config $Entry -Key 'User')) {
    $user = [string](Get-RequiredFindingConfigValue -Config $Entry -Key 'User')
  }

  return [ordered]@{
    Description = $description
    Ts = $timestamp
    User = $user
  }
}

function Read-RequiredFindingsConfig {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Path
  )

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    return [ordered]@{}
  }

  try {
    $rawText = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    $scriptBlock = [scriptblock]::Create($rawText)
    $rawConfig = & $scriptBlock
  }
  catch {
    throw "Failed reading required findings configuration file '$Path': $($_.Exception.Message)"
  }

  $config = [ordered]@{}
  foreach ($testKey in @(Get-RequiredFindingConfigKeys -Config $rawConfig | Sort-Object)) {
    $normalizedTestName = Normalize-RequiredFindingTestName -TestName ([string]$testKey)
    if ([string]::IsNullOrWhiteSpace($normalizedTestName)) {
      continue
    }

    $rawTestFindings = Get-RequiredFindingConfigValue -Config $rawConfig -Key $testKey
    $testFindings = [ordered]@{}

    foreach ($signatureKey in @(Get-RequiredFindingConfigKeys -Config $rawTestFindings | Sort-Object)) {
      $signatureText = ([string]$signatureKey).Trim().ToLowerInvariant()
      if ($signatureText -notmatch '^[0-9a-f]{8}$') {
        throw "Invalid required finding signature '$signatureKey' in '$Path' for test '$normalizedTestName'."
      }

      $rawEntry = Get-RequiredFindingConfigValue -Config $rawTestFindings -Key $signatureKey
      $testFindings[$signatureText] = Convert-RequiredFindingEntryToHashtable -Entry $rawEntry
    }

    if ($testFindings.Count -gt 0) {
      $config[$normalizedTestName] = $testFindings
    }
  }

  return $config
}

function ConvertTo-RequiredFindingsPowerShellString {
  [CmdletBinding()]
  param(
    [AllowNull()][string]$Text
  )

  $value = [string]$Text
  return ("'" + ($value -replace "'", "''") + "'")
}

function Save-RequiredFindingsConfig {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)]$RequiredFindings
  )

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add('@{') | Out-Null

  foreach ($testName in @(Get-RequiredFindingConfigKeys -Config $RequiredFindings | Sort-Object)) {
    $testFindings = Get-RequiredFindingConfigValue -Config $RequiredFindings -Key $testName
    $lines.Add(("    {0} = @{{" -f (ConvertTo-RequiredFindingsPowerShellString -Text ([string]$testName)))) | Out-Null

    foreach ($signature in @(Get-RequiredFindingConfigKeys -Config $testFindings | Sort-Object)) {
      $entry = Convert-RequiredFindingEntryToHashtable -Entry (Get-RequiredFindingConfigValue -Config $testFindings -Key $signature)
      $timestamp = $entry.Ts
      if ($null -eq $timestamp) {
        $timestamp = Get-Date
      }

      $lines.Add((
          "        {0} = @{{Description = {1}; Ts = [datetime]{2}; User = {3}}};" -f
          (ConvertTo-RequiredFindingsPowerShellString -Text ([string]$signature).ToLowerInvariant()),
          (ConvertTo-RequiredFindingsPowerShellString -Text $entry.Description),
          (ConvertTo-RequiredFindingsPowerShellString -Text ($timestamp.ToString('yyyy-MM-dd HH:mm'))),
          (ConvertTo-RequiredFindingsPowerShellString -Text $entry.User)
        )) | Out-Null
    }

    $lines.Add('    };') | Out-Null
  }

  $lines.Add('}') | Out-Null

  $parentDir = Split-Path -Parent $Path
  if (-not [string]::IsNullOrWhiteSpace($parentDir) -and (-not (Test-Path -LiteralPath $parentDir -PathType Container))) {
    New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
  }

  Set-Content -LiteralPath $Path -Value $lines -Encoding UTF8
}

function Set-RequiredFindingEntry {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$TestName,
    [Parameter(Mandatory)][string]$Signature,
    [string]$Description,
    [datetime]$Timestamp = (Get-Date),
    [string]$User = $(
      try {
        [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
      }
      catch {
        [string]$env:USERNAME
      }
    )
  )

  $normalizedTestName = Normalize-RequiredFindingTestName -TestName $TestName
  if ([string]::IsNullOrWhiteSpace($normalizedTestName)) {
    throw "You must supply a -Test"
  }

  $normalizedSignature = ([string]$Signature).Trim().ToLowerInvariant()
  if ($normalizedSignature -notmatch '^[0-9a-f]{8}$') {
    throw "Invalid -Signature: $Signature"
  }

  $config = Read-RequiredFindingsConfig -Path $Path
  if (-not (Test-RequiredFindingConfigKey -Config $config -Key $normalizedTestName)) {
    $config[$normalizedTestName] = [ordered]@{}
  }

  if (Test-RequiredFindingConfigKey -Config $config[$normalizedTestName] -Key $normalizedSignature) {
    $existingEntry = Convert-RequiredFindingEntryToHashtable -Entry $config[$normalizedTestName][$normalizedSignature]
    if ([string]$existingEntry.Description -ceq [string]$Description) {
      return
    }
  }

  $config[$normalizedTestName][$normalizedSignature] = [ordered]@{
    Description = [string]$Description
    Ts = $Timestamp
    User = [string]$User
  }

  Save-RequiredFindingsConfig -Path $Path -RequiredFindings $config
}

function Get-RequiredFindingsForTest {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$RequiredFindings,
    [Parameter(Mandatory)][string]$FunctionName
  )

  $shortName = Normalize-RequiredFindingTestName -TestName $FunctionName
  $keysToTry = @($FunctionName, "HealthTest-$shortName", $shortName)

  foreach ($key in $keysToTry) {
    if ([string]::IsNullOrWhiteSpace($key)) {
      continue
    }

    if (Test-RequiredFindingConfigKey -Config $RequiredFindings -Key $key) {
      return (Get-RequiredFindingConfigValue -Config $RequiredFindings -Key $key)
    }
  }

  return $null
}

function Get-MissingRequiredFindings {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][object[]]$Records,
    [Parameter(Mandatory)]$RequiredFindingsForTest
  )

  $emittedSignatures = @(
    $Records |
      Where-Object { $_ -and $_.PSObject.Properties['Hash'] } |
      ForEach-Object { ([string]$_.Hash).Trim().ToLowerInvariant() } |
      Where-Object { $_ -match '^[0-9a-f]{8}$' } |
      Sort-Object -Unique
  )

  $missing = New-Object System.Collections.Generic.List[object]
  foreach ($signature in @(Get-RequiredFindingConfigKeys -Config $RequiredFindingsForTest | Sort-Object)) {
    $normalizedSignature = ([string]$signature).Trim().ToLowerInvariant()
    if ($normalizedSignature -notin $emittedSignatures) {
      $entry = Convert-RequiredFindingEntryToHashtable -Entry (Get-RequiredFindingConfigValue -Config $RequiredFindingsForTest -Key $signature)
      $missing.Add([pscustomobject]@{
          Signature = $normalizedSignature
          Description = [string]$entry.Description
          Ts = $entry.Ts
          User = [string]$entry.User
        }) | Out-Null
    }
  }

  return $missing.ToArray()
}

function Invoke-RequiredFindingsValidation {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$FunctionName,
    [Parameter(Mandatory)][object[]]$Records,
    [Parameter(Mandatory)]$RequiredFindings
  )

  $requiredFindingsForTest = Get-RequiredFindingsForTest -RequiredFindings $RequiredFindings -FunctionName $FunctionName
  if ($null -eq $requiredFindingsForTest) {
    return @($Records)
  }

  $shortName = Normalize-RequiredFindingTestName -TestName $FunctionName
  $missingFindings = @(Get-MissingRequiredFindings -Records $Records -RequiredFindingsForTest $requiredFindingsForTest)
  if ($missingFindings.Count -eq 0) {
    return @($Records)
  }

  $validationFailures = @()
  foreach ($missingFinding in $missingFindings) {
    $failureMessage = [string]$missingFinding.Description
    if ([string]::IsNullOrWhiteSpace($failureMessage)) {
      $failureMessage = "Required finding with signature $($missingFinding.Signature) was not emitted."
    }

    $validationFailures += Log-Failure $failureMessage -Comment "Required finding with signature $($missingFinding.Signature) was not emitted by $shortName" -Emitter $FunctionName
  }

  return @($Records) + @($validationFailures)
}


function Write-HealthFinding {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][object]$Record,
    [Parameter(Mandatory)][string]$Emitter,
    [switch]$Suppressed
  )

  $observation = $null
  if ($Record.SuppressRepeats) {
    try {
      $hash = Get-StringSignature -InputString $Record.Msg
      $observation = Update-RepeatSuppressionState -Path $script:Config.RepeatSuppressionPath -TestName $Emitter -Hash $hash
    }
    catch {
      Log-Warning 'Could not update SuppressRepeats state; repeat suppression was not applied.' -Comment "Test: $Emitter`n$($_.Exception.Message)" -Emitter 'Get-ComputerHealth'
    }
  }
  Log-Msg -Level $Record.Level -Msg $Record.Msg -Comment $Record.Comment -Emitter $Emitter -Suppressed:$Suppressed -SuppressionSource 'SuppressedTag' -SuppressRepeats:$Record.SuppressRepeats -RepeatObservation $observation
}

function Invoke-HealthTest {
  <#
.SYNOPSIS
Invoke a named health-test function and return a structured result object.

.OUTPUTS
[pscustomobject] with properties:
FunctionName, Time, ElapsedMilliseconds, Output, Success, Error, Category, Reason, FullyQualifiedErrorId, ScriptStackTrace
#>
  [CmdletBinding()]
  [OutputType([pscustomobject])]
  param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$FunctionName,
    [hashtable]$Worker
  )

  $metaForExclude = Get-HealthTestTagsMetadata -FunctionName $FunctionName
  $markTestMessagesSuppressed = 'Suppressed' -in $metaForExclude.Tags
  $baseFunctionName = "HealthTest-$($metaForExclude.TestName)"
  if (($ExcludeTests -contains $FunctionName) -or ($ExcludeTests -contains $baseFunctionName) -or ($ExcludeTests -contains $metaForExclude.TestName)) {
    Log-Debug "Skipping test $FunctionName"
    return
  }

  if ($FunctionName -eq 'HealthTest-DfsrBacklog' -and $DeferDfsrBacklog) {
    if ($computerSystem.Domain) {
      [pscustomobject]@{ DfsrBacklogDomain = [string]$computerSystem.Domain }
    } else {
      Log-Warning 'Could not identify the domain for the SYSVOL backlog check.' -Emitter $FunctionName
    }
    return
  }

  Write-Progress -Activity "Starting test $FunctionName"
  Log-debug "Starting test $FunctionName"
  $cmd = Get-Command -Name $FunctionName -CommandType Function -ErrorAction SilentlyContinue
  if (-not $cmd) {
    Log-failure "(Program Error) Health test function '$FunctionName' not found"
    return
  }

  $oldEap = $ErrorActionPreference
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  try {
    $cntProperRecord = 0
    $cntImproperRecord = 0
    $legacyLogDetected = $false
    $supplementalOutputLines = New-Object 'System.Collections.Generic.List[string]'
    $pendingOutputRecords = New-Object 'System.Collections.Generic.List[object]'
    $ErrorActionPreference = 'Stop'

    $domain = if ($FunctionName -eq 'HealthTest-DfsrBacklog') { $DfsrBacklogDomain }
    $result = Invoke-TimedHealthTest -Worker $Worker -Target $FunctionName -Slow:$metaForExclude.IsSlowTest -Domain $domain

    foreach ($item in $result) {
      if ($item -is [System.Management.Automation.WarningRecord]) {
        $record = Convert-WarningLikeObjectToLogRecord -Value $item
        [void]$pendingOutputRecords.Add([pscustomobject]@{
            Type = 'warning'
            Value = $record
          })
        $cntProperRecord += 1
      }
      elseif ($item -and $item.PSObject.Properties['Hash'] -and $null -ne $item.PSObject.Properties['Message'] -and $item.PSObject.Properties['level']) {
        $legacyLogDetected = $true
        $cntProperRecord += 1
        if ($markTestMessagesSuppressed -and ([string]$item.level).ToLowerInvariant() -ne 'debug') {
          $item | Add-Member -NotePropertyName Suppressed -NotePropertyValue $true -Force
          if (-not $item.PSObject.Properties['SuppressionSource'] -or -not $item.SuppressionSource) {
            $item | Add-Member -NotePropertyName SuppressionSource -NotePropertyValue 'SuppressedTag' -Force
          }
        }
        [void]$pendingOutputRecords.Add([pscustomobject]@{
            Type = 'legacy'
            Value = $item
          })
      }
      elseif ($item -is [string]) {
        $text = [string]$item
        if (-not [string]::IsNullOrWhiteSpace($text)) {
          [void]$supplementalOutputLines.Add($text.Trim())
        }
      }
      else {
        $objType = $item.GetType().FullName
        $objText = ($item | Out-String).Trim()
        if ([string]::IsNullOrWhiteSpace($objText)) { $objText = '<empty object serialization>' }
        [void]$supplementalOutputLines.Add("Converted output object of type $objType")
        [void]$supplementalOutputLines.Add($objText)
      }
    }

    $lastWarningEntry = $null
    for ($i = $pendingOutputRecords.Count - 1; $i -ge 0; $i--) {
      if ($pendingOutputRecords[$i].Type -eq 'warning') {
        $lastWarningEntry = $pendingOutputRecords[$i]
        break
      }
    }

    if ($supplementalOutputLines.Count -gt 0) {
      if ($null -ne $lastWarningEntry) {
        $existingComment = [string]$lastWarningEntry.Value.Comment
        $supplementalComment = (Compress-HealthDiagnosticOutputLines -Lines @($supplementalOutputLines)) -join "`n"
        if (-not [string]::IsNullOrWhiteSpace($supplementalComment)) {
          if ([string]::IsNullOrWhiteSpace($existingComment)) {
            $lastWarningEntry.Value.Comment = $supplementalComment
          }
          else {
            $lastWarningEntry.Value.Comment = $existingComment.TrimEnd() + "`n" + $supplementalComment
          }
        }
      }
      else {
        foreach ($supplementalLine in $supplementalOutputLines) {
          if ([string]::IsNullOrWhiteSpace($supplementalLine)) { continue }
          $parts = Convert-TextToLogRecord $supplementalLine
          $cntImproperRecord += 1
          Log-Debug $parts.Message -Comment $parts.Comment
        }
      }
    }

    foreach ($pendingRecord in $pendingOutputRecords) {
      if ($pendingRecord.Type -eq 'warning') {
        $record = $pendingRecord.Value
        Write-HealthFinding -Record $record -Emitter $FunctionName -Suppressed:$markTestMessagesSuppressed
      }
      else {
        Write-Output $pendingRecord.Value
      }
    }

    if ($legacyLogDetected) {
      $sourceScript = $cmd.ScriptBlock.File
      $sourceLabel = if ([string]::IsNullOrWhiteSpace($sourceScript)) { "function '$FunctionName'" } else { "script '$sourceScript'" }
      Log-Notice "Consider modernizing the code in $sourceLabel to use Write-Warning instead of Log-Pass/Log-Failure/..."
    }

    if ($cntProperRecord -eq 0 -and $cntImproperRecord -eq 0) {
      Log-notice "$FunctionName returned no output (this is due to a programmer's mistake; the test may or may not have passed)"
    }
  }
  catch [System.TimeoutException] {
    throw
  }
  catch {
    $err = $_
    $inv = $err.InvocationInfo

    # Try to locate the inner (real) throw site from the script stack trace
    $innerFunc = $null; $innerFile = $null; $innerLine = $null; $innerCode = $null

    # The ScriptStackTrace has lines like:
    # "at HealthTest-Whatever, C:\path\Module.psm1: line 123"
    $frames = ($err.ScriptStackTrace -split "`r?`n") |
    Where-Object { $_ -match ':\s*line\s+\d+' }

    # Prefer the first frame that is NOT this wrapper function
    $frame = $frames | Where-Object { $_ -notmatch '\bInvoke-HealthTest\b' } | Select-Object -First 1
    if (-not $frame) { $frame = $frames | Select-Object -First 1 } # fallback

    if ($frame -and $frame -match '^(?:at\s+)?([^,]+),\s*(.+?):\s*line\s+(\d+)\s*$') {
      $innerFunc = $matches[1].Trim()
      $innerFile = $matches[2].Trim()
      $innerLine = [int]$matches[3]

      # Try to fetch the actual source line (best-effort)
      try {
        if ($innerFile -and (Test-Path -LiteralPath $innerFile)) {
          $innerCode = (Get-Content -LiteralPath $innerFile -TotalCount $innerLine)[-1]
        }
      }
      catch { Log-Debug "Program Error: Failed to fetch the actual source line" }
    }

    # Build a helpful message with graceful fallbacks
    $baseMsg = Get-LeftString $err.Exception.GetBaseException().Message 500
    $outerLine = $inv.ScriptLineNumber
    $outerCode = $inv.Line

    $details =
    if ($innerLine -and $innerFunc) {
      "Throw site: $innerFunc" +
      ($(if ($innerFile) { "`nFile: $innerFile" } else { "" })) +
      "`nLine: $innerLine" +
      ($(if ($innerCode) { "`n  #       Code: $innerCode" } else { "" }))
    }
    else {
      # Fallback to the catcher's position info
      "Throw site unknown from stack; fallback to caller:`n  #       Line #$($outerLine): $outerCode"
    }

    Log-Failure "(Program Error) Exception while running '$FunctionName'" `
      -Comment "details: $baseMsg`n$details`nA Program Error during a test means either that the test failed or that its code has a bug." `
      -Emitter $(if ($innerFunc) { $innerFunc } else { $FunctionName })
  }
  finally {
    $sw.Stop()
    $ErrorActionPreference = $oldEap
    Write-Progress -Activity "Starting test $FunctionName" -Completed
  }

  Log-debug "Done with test $FunctionName in $([int]$sw.ElapsedMilliseconds) ms"
}

function Get-CustomTestScriptReferenceComment {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$ScriptPath
  )

  "(see custom test '$ScriptPath')"
}

function Add-CustomTestScriptReferenceComment {
  [CmdletBinding()]
  param(
    [AllowEmptyString()][string]$Comment = '',
    [Parameter(Mandatory)][string]$ScriptPath
  )

  $reference = Get-CustomTestScriptReferenceComment -ScriptPath $ScriptPath
  $trimmedComment = [string]$Comment
  if ([string]::IsNullOrWhiteSpace($trimmedComment)) {
    return $reference
  }

  $trimmedComment = $trimmedComment.Trim()
  if ($trimmedComment -match [regex]::Escape($reference)) {
    return $trimmedComment
  }

  return ($trimmedComment + "`n" + $reference)
}

function Get-CustomHealthTestFilesFromPath {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Path
  )

  $resolved = $null
  try {
    $resolved = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path
  }
  catch {
    Log-Debug "Path '$Path' was not found while resolving custom health tests."
    return @()
  }

  if (Test-Path -LiteralPath $resolved -PathType Container) {
    return @(Get-ChildItem -LiteralPath $resolved -Filter *.ps1 -File -ErrorAction SilentlyContinue | Sort-Object FullName)
  }

  if ((Test-Path -LiteralPath $resolved -PathType Leaf) -and ($resolved -like '*.ps1')) {
    return @((Get-Item -LiteralPath $resolved -ErrorAction SilentlyContinue))
  }

  Log-Debug "Path '$Path' was ignored because it is neither a folder nor a .ps1 script."
  return @()
}

function Resolve-CustomHealthTestScriptSelection {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Selection,
    [string]$CustomTestsPath
  )

  if ([string]::IsNullOrWhiteSpace($Selection)) {
    return $null
  }

  $trimmedSelection = $Selection.Trim()
  if ($trimmedSelection -notlike '*.ps1') {
    return $null
  }

  if (($trimmedSelection -match '^[.][\\/]') -or
      ($trimmedSelection -match '^[.][.][\\/]') -or
      ($trimmedSelection -match '[\\/]') -or
      [System.IO.Path]::IsPathRooted($trimmedSelection)) {
    $resolvedBySelection = Resolve-Path -LiteralPath $trimmedSelection -ErrorAction SilentlyContinue
    if ($resolvedBySelection -and (Test-Path -LiteralPath $resolvedBySelection.Path -PathType Leaf)) {
      return (Get-Item -LiteralPath $resolvedBySelection.Path -ErrorAction SilentlyContinue)
    }
    return $null
  }

  $candidateRoots = @()
  if (-not [string]::IsNullOrWhiteSpace($CustomTestsPath)) {
    $candidateRoots += $CustomTestsPath
  }
  if ($script:Config.DefaultCustomTestsPath -and ($script:Config.DefaultCustomTestsPath -notin $candidateRoots)) {
    $candidateRoots += $script:Config.DefaultCustomTestsPath
  }

  foreach ($candidateRoot in $candidateRoots) {
    $files = @(Get-CustomHealthTestFilesFromPath -Path $candidateRoot)
    $match = $files | Where-Object { $_.Name -ieq $trimmedSelection } | Select-Object -First 1
    if ($match) {
      return $match
    }
  }

  return $null
}

function Invoke-CustomHealthTestScript {
  [CmdletBinding()]
  [OutputType([pscustomobject])]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ScriptPath
  )

  if (($ExcludeTests -contains $ScriptPath) -or
      ($ExcludeTests -contains (Split-Path -Leaf $ScriptPath))) {
    Log-Debug "Skipping custom test $ScriptPath"
    return
  }

  Assert-HealthScriptPath $ScriptPath
  Write-Progress -Activity "Starting custom test $ScriptPath"
  Log-Debug "Starting custom test $ScriptPath"
  $oldEap = $ErrorActionPreference
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  try {
    $cntProperRecord = 0
    $cntImproperRecord = 0
    $legacyLogDetected = $false
    $ErrorActionPreference = 'Stop'

    $isSlow = Test-HealthTestIsSlow -Definition (Get-Content -LiteralPath $ScriptPath -Raw)
    if ($isSlow -and $SkipSlowTests) {
      Log-Info "Skipping slow custom test $ScriptPath because of -SkipSlowTests switch"
      return
    }
    $result = Invoke-TimedHealthTest -Worker $script:HealthTestWorker -Target $ScriptPath -Slow:$isSlow

    foreach ($item in $result) {
      if ($item -is [System.Management.Automation.WarningRecord]) {
        $record = Convert-WarningLikeObjectToLogRecord -Value $item
        $record.Comment = Add-CustomTestScriptReferenceComment -Comment $record.Comment -ScriptPath $ScriptPath
        Write-HealthFinding -Record $record -Emitter $ScriptPath
        $cntProperRecord += 1
      }
      elseif ($item -and $item.PSObject.Properties['Hash'] -and $null -ne $item.PSObject.Properties['Message'] -and $item.PSObject.Properties['level']) {
        $legacyLogDetected = $true
        $cntProperRecord += 1
        $existingComment = ''
        if ($item.PSObject.Properties['Comment']) {
          $existingComment = [string]$item.Comment
        }
        $item | Add-Member -NotePropertyName Comment -NotePropertyValue (Add-CustomTestScriptReferenceComment -Comment $existingComment -ScriptPath $ScriptPath) -Force
        $item | Add-Member -NotePropertyName Emitter -NotePropertyValue $ScriptPath -Force
        Write-Output $item
      }
      elseif ($item -is [string]) {
        $parts = Convert-TextToLogRecord $item
        $cntImproperRecord += 1
        Log-Debug $parts.Message -Comment $parts.Comment -Emitter $ScriptPath
      }
      else {
        $cntImproperRecord += 1
        $objType = $item.GetType().FullName
        $objText = ($item | Out-String).Trim()
        if ([string]::IsNullOrWhiteSpace($objText)) { $objText = '<empty object serialization>' }
        Log-Debug "Converted output object of type $objType" -Comment $objText -Emitter $ScriptPath
      }
    }

    if ($legacyLogDetected) {
      $legacyComment = Add-CustomTestScriptReferenceComment -ScriptPath $ScriptPath
      Log-Notice "Consider modernizing the code in custom test script '$ScriptPath' to use Write-Warning instead of Log-Pass/Log-Failure/..." -Comment $legacyComment -Emitter $ScriptPath
    }

    if ($cntProperRecord -eq 0 -and $cntImproperRecord -eq 0) {
      $comment = Add-CustomTestScriptReferenceComment -ScriptPath $ScriptPath
      Log-Notice "Custom test script '$ScriptPath' returned no output (this is due to a programmer's mistake; the test may or may not have passed)" -Comment $comment -Emitter $ScriptPath
    }
  }
  catch [System.TimeoutException] {
    $comment = Add-CustomTestScriptReferenceComment -ScriptPath $ScriptPath
    Log-Failure $_.Exception.Message -Comment $comment -Emitter $ScriptPath
  }
  catch {
    $err = $_
    $inv = $err.InvocationInfo
    $innerFunc = $null
    $innerFile = $null
    $innerLine = $null
    $innerCode = $null

    $frames = ($err.ScriptStackTrace -split "`r?`n") |
    Where-Object { $_ -match ':\s*line\s+\d+' }

    $frame = $frames | Where-Object { $_ -notmatch '\bInvoke-CustomHealthTestScript\b' } | Select-Object -First 1
    if (-not $frame) { $frame = $frames | Select-Object -First 1 }

    if ($frame -and $frame -match '^(?:at\s+)?([^,]+),\s*(.+?):\s*line\s+(\d+)\s*$') {
      $innerFunc = $matches[1].Trim()
      $innerFile = $matches[2].Trim()
      $innerLine = [int]$matches[3]

      try {
        if ($innerFile -and (Test-Path -LiteralPath $innerFile)) {
          $innerCode = (Get-Content -LiteralPath $innerFile -TotalCount $innerLine)[-1]
        }
      }
      catch {
        Log-Debug "Program Error: Failed to fetch the actual source line" -Emitter $ScriptPath
      }
    }

    $baseMsg = Get-LeftString $err.Exception.GetBaseException().Message 500
    $outerLine = $inv.ScriptLineNumber
    $outerCode = $inv.Line
    $locationDetails =
    if ($innerLine) {
      "Throw site: $ScriptPath" +
      ($(if ($innerFunc) { "`nFunction: $innerFunc" } else { "" })) +
      ($(if ($innerFile) { "`nFile: $innerFile" } else { "" })) +
      "`nLine: $innerLine" +
      ($(if ($innerCode) { "`n  #       Code: $innerCode" } else { "" }))
    }
    else {
      "Throw site unknown from stack; fallback to caller:`n  #       Line #$($outerLine): $outerCode"
    }

    $comment = "details: $baseMsg`n$locationDetails`n$(Add-CustomTestScriptReferenceComment -ScriptPath $ScriptPath)`nA Program Error during a test means either that the test failed or that its code has a bug."
    Log-Failure "(Program Error) Exception while running custom test script '$ScriptPath'" -Comment $comment -Emitter $ScriptPath
  }
  finally {
    $sw.Stop()
    $ErrorActionPreference = $oldEap
    Write-Progress -Activity "Starting custom test $ScriptPath" -Completed
  }

  Log-Debug "Done with custom test $ScriptPath in $([int]$sw.ElapsedMilliseconds) ms" -Emitter $ScriptPath
}

function Get-HealthTest($allHealthTests) {
  <#
.SYNOPSIS
Lists all loaded HealthTest-* functions with their description text.
#>
  [CmdletBinding()]
  [OutputType([pscustomobject])]

  $allHealthTests | ForEach-Object {
    $definition = $_.Definition
    $description = $null

    if ($definition) {
      $match = [regex]::Match($definition, '(?im)^\s*Description:\s*(.+?)\s*$')
      if ($match.Success) {
        $description = $match.Groups[1].Value.Trim()
      }
    }

    [pscustomobject]@{
      Name        = $_.Name
      Description = $description
    }
  }
}

function Get-BuiltInHealthTestHostRequirement {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$ScriptPath
  )

  $lines = @(Get-Content -LiteralPath $ScriptPath -TotalCount 12 -ErrorAction Stop)
  foreach ($line in $lines) {
    if ($line -match '^\s*#\s*HostRequirement:\s*(?<Value>[A-Za-z]+)\s*$') {
      return $matches['Value']
    }
  }

  return 'All'
}

function Test-BuiltInHealthTestHostRequirement {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$HostRequirement,
    [bool]$HostIsVirtualMachine,
    [bool]$HostIsMobile,
    [bool]$HostIsInDomain,
    [bool]$HostIsServer,
    [bool]$HostIsDomainController,
    [bool]$HostIsPrimaryDomainController,
    [bool]$HostIsDnsServer,
    [bool]$HostIsDhcpServer,
    [bool]$HostIsHyperV
  )

  switch ($HostRequirement.ToLowerInvariant()) {
    'all' { return $true }
    'vm' { return $HostIsVirtualMachine }
    'mobile' { return $HostIsMobile }
    'domainjoined' { return $HostIsInDomain }
    'domainjoinednotdc' { return ($HostIsInDomain -and (-not $HostIsDomainController)) }
    'server' { return $HostIsServer }
    'workstation' { return (-not $HostIsServer) }
    'dc' { return $HostIsDomainController }
    'pdc' { return $HostIsPrimaryDomainController }
    'dnsserver' { return $HostIsDnsServer }
    'dhcpserver' { return $HostIsDhcpServer }
    'hyperv' { return $HostIsHyperV }
    default { throw "Unsupported HostRequirement '$HostRequirement'." }
  }
}

function Get-BuiltInHealthTestDirectories {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$ScriptRoot,
    [switch]$IncludeStateChangingTests
  )

  $directories = @(
    Join-Path -Path $ScriptRoot -ChildPath 'health-tests'
  )

  if ($IncludeStateChangingTests) {
    $directories += Join-Path -Path $ScriptRoot -ChildPath 'health-tests\HealthTests-that-do-change-state'
  }

  return $directories
}

function Get-BuiltInHealthTestScriptsToImport {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$HealthTestsPath,
    [switch]$IncludeAll,
    [bool]$HostIsVirtualMachine,
    [bool]$HostIsMobile,
    [bool]$HostIsInDomain,
    [bool]$HostIsServer,
    [bool]$HostIsDomainController,
    [bool]$HostIsPrimaryDomainController,
    [bool]$HostIsDnsServer,
    [bool]$HostIsDhcpServer,
    [bool]$HostIsHyperV
  )

  $selectedFiles = @(
    Get-ChildItem -Path $HealthTestsPath -Filter 'HealthTest-*.ps1' -File |
    Sort-Object Name |
    ForEach-Object {
      $shouldLoad = $true
      if (-not $IncludeAll) {
        $requirement = Get-BuiltInHealthTestHostRequirement -ScriptPath $_.FullName
        $requirementParams = @{
          HostRequirement                = $requirement
          HostIsVirtualMachine           = $HostIsVirtualMachine
          HostIsMobile                   = $HostIsMobile
          HostIsInDomain                 = $HostIsInDomain
          HostIsServer                   = $HostIsServer
          HostIsDomainController         = $HostIsDomainController
          HostIsPrimaryDomainController  = $HostIsPrimaryDomainController
          HostIsDnsServer                = $HostIsDnsServer
          HostIsDhcpServer               = $HostIsDhcpServer
          HostIsHyperV                   = $HostIsHyperV
        }
        $shouldLoad = Test-BuiltInHealthTestHostRequirement @requirementParams
      }

      if ($shouldLoad) {
        $_
      }
    }
  )

  return $selectedFiles
}

function Invoke-HealthTestsFromFolder {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true, Position = 0)]
    [Alias('ScriptPath')]
    [string]$FolderPath
  )

  if (-not (Test-Path -LiteralPath $FolderPath)) {
    Log-Debug "Custom health test path '$FolderPath' was not found."
    return
  }

  $files = @(Get-CustomHealthTestFilesFromPath -Path $FolderPath)
  if (-not $files) { return }

  foreach ($file in $files) {
    $scriptPath = $null

    if ($file -is [string]) {
      $scriptPath = $file
    }
    elseif ($file -and $file.PSObject.Properties['FullName']) {
      $scriptPath = [string]$file.FullName
    }

    if ([string]::IsNullOrWhiteSpace($scriptPath)) {
      Log-Warning "Skipping a custom test entry from '$FolderPath' because its script path could not be determined."
      continue
    }

    Invoke-CustomHealthTestScript -ScriptPath $scriptPath
  }

  Log-Info "Ran $($files.Count) custom health test script(s) from '$FolderPath'."
}

function Write-UsageHelp {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    'PSAvoidUsingWriteHost', '',
    Justification = 'Only triggered by interactive use.'
  )]
  param()

  Write-Host -ForegroundColor Cyan  "$((Split-Path $PSCommandPath -Leaf) -replace '.ps1') version $VERSION, Nick Demou, enLogic"
  Write-Host -ForegroundColor Gray  ""
  Write-Host -ForegroundColor Gray  "Most often you want to use me like this:"
  Write-Host -ForegroundColor White "    `$out = $PSCommandPath -OutputConsoleMessages -Hide " -NoNewline
  Write-Host -ForegroundColor DarkCyan "DIP"
  Write-Host -ForegroundColor Gray  "          # (-Hide DIP means: hide Debug, Informational and Pass messages)"
  Write-Host -ForegroundColor White "    `$out | ogv # or similar"
  Write-Host -ForegroundColor Gray  ""
  return
}

function Test-HealthTestIsSlow {
  param([string]$Definition)

  $impactMatch = [regex]::Match($Definition, '(?im)^\s*Impact:\s*(.+?)\s*$')
  if ($impactMatch.Success) {
    foreach ($term in ($impactMatch.Groups[1].Value -split '[,;]')) {
      if ($term -match '^\s*(High\s*\(\s*Time\s*\)|Time\s*\(\s*High\s*\))\s*$') {
        return $true
      }
    }
  }
  return $false
}

function Get-HealthTestTagsMetadata {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$FunctionName
  )

  $normalizedTestName = $FunctionName -replace '^HealthTest-', ''
  $tags = @()

  $cmd = Get-Command -Name $FunctionName -CommandType Function -ErrorAction SilentlyContinue
  $definition = if ($cmd) { [string]$cmd.Definition } else { '' }

  $tagsLine = $null
  if ($definition) {
    $tagMatch = [regex]::Match($definition, '(?im)^\s*Tags:\s*(.+?)\s*$')
    if ($tagMatch.Success) {
      $tagsLine = $tagMatch.Groups[1].Value.Trim()
    }
  }

  if ($tagsLine) {
    $tags = @(
      $tagsLine -split '[,;]' |
      ForEach-Object { $_.Trim() } |
      Where-Object { $_ } |
      Sort-Object -Unique
    )
  }

  [pscustomobject]@{
    FunctionName         = $FunctionName
    TestName             = $normalizedTestName
    Tags                 = @($tags)
    IsSlowTest           = Test-HealthTestIsSlow -Definition $definition
    IsPolicyTest         = ('Policy' -in $tags)
    IsSuppressedTest     = ('Suppressed' -in $tags)
    IsQuickEssentialTest = ('Essential' -in $tags)
  }
}

function Test-PolicyAutosetAlreadyPerformed {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$PolicyTestName,
    [Parameter(Mandatory)][int]$PolicyBaselineVersion,
    [Parameter(Mandatory)][string]$SuppressionFilePath
  )

  if (-not (Test-Path -LiteralPath $SuppressionFilePath)) { return $false }
  $marker = Get-PolicyAutosetMarker -PolicyTestName $PolicyTestName -PolicyBaselineVersion $PolicyBaselineVersion
  $legacyMarker = "POLICY_TEST_WAS_RUN: $PolicyTestName"
  foreach ($line in (Get-Content -LiteralPath $SuppressionFilePath -ErrorAction SilentlyContinue)) {
    if (-not $line) { continue }

    $trimmedLine = $line.Trim()
    if ($trimmedLine -eq $marker) { return $true }

    if (($PolicyBaselineVersion -eq 1) -and ($trimmedLine -eq $legacyMarker)) {
      return $true
    }
  }
  return $false
}

function Get-PolicyBaselineVersion {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$FunctionName
  )

  $cmd = Get-Command -Name $FunctionName -CommandType Function -ErrorAction SilentlyContinue
  $definition = if ($cmd) { [string]$cmd.Definition } else { '' }
  if (-not $definition) { return 0 }

  $matches = @([regex]::Matches($definition, '(?im)^\s*Policy baseline version:\s*(.+?)\s*$'))
  if ($matches.Count -eq 0) { return 0 }
  if ($matches.Count -gt 1) {
    throw "Multiple Policy baseline version lines found in $FunctionName."
  }

  $versionText = ([string]$matches[0].Groups[1].Value).Trim()
  if ($versionText -notmatch '^\d+$') {
    throw "Invalid Policy baseline version '$versionText' in $FunctionName. Use a non-negative integer."
  }

  return [int]$versionText
}

function Get-PolicyAutosetMarker {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$PolicyTestName,
    [Parameter(Mandatory)][int]$PolicyBaselineVersion
  )

  return "POLICY_TEST_WAS_RUN: $PolicyTestName baseline=$PolicyBaselineVersion"
}

function Invoke-HealthTestWithPolicyAutoset {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$FunctionName
  )

  $meta = Get-HealthTestTagsMetadata -FunctionName $FunctionName
  if ($SkipSlowTests -and $meta.IsSlowTest) {
    Log-Info "Skipping slow test $FunctionName because of -SkipSlowTests switch"
    return
  }
  if ($SkipPolicyTests -and $meta.IsPolicyTest) {
    Log-Info "Skipping policy test $FunctionName because of -SkipPolicyTests switch"
    return
  }
  if ($SkipNonEssentialTests -and (-not $meta.IsQuickEssentialTest)) {
    Log-Info "Skipping non-essential test $FunctionName because of -SkipNonEssentialTests (-Quick) switch"
    return
  }
  $isPolicyTest = $meta.IsPolicyTest
  $policyTestName = $meta.TestName
  $policyBaselineVersion = Get-PolicyBaselineVersion -FunctionName $FunctionName
  $shouldAutoset = $isPolicyTest -and (-not $DontAutosetPolicy) -and `
  (-not (Test-PolicyAutosetAlreadyPerformed -PolicyTestName $policyTestName -PolicyBaselineVersion $policyBaselineVersion -SuppressionFilePath $script:Config.SuppressSignaturesPath))

  try {
    $records = @(Invoke-HealthTest -FunctionName $FunctionName -Worker $script:HealthTestWorker)
  }
  catch [System.TimeoutException] {
    Log-Failure $_.Exception.Message -Emitter $FunctionName
    return
  }
  if ($FunctionName -eq 'HealthTest-DfsrBacklog' -and $DeferDfsrBacklog) {
    return $records
  }

  if ($shouldAutoset) {
    $policyFindings = @(
      $records |
      Where-Object { $_.Level -in @('notice', 'warning') -and (-not $_.Suppressed) -and ($_.Hash -match '^[0-9a-f]{8}$') }
    )

    $newSuppressionSigs = @($policyFindings | Select-Object -ExpandProperty Hash -Unique)
    $sigToMessage = @{}
    foreach ($finding in $policyFindings) {
      if (-not $sigToMessage.ContainsKey($finding.Hash)) {
        $sigToMessage[$finding.Hash] = [string]$finding.Message
      }
    }

    foreach ($sig in $newSuppressionSigs) {
      $findingMessage = $sigToMessage[$sig]
      $line = "$sig # $(Get-Date -format yyyy-MM-dd` HH:mm) # policy auto-baseline from $($meta.TestName): $findingMessage"
      Add-AsciiLine -Line $line -Path $script:Config.SuppressSignaturesPath
    }
    if ($newSuppressionSigs.Count -gt 0) {
      Add-LogSuppressedSignatures -Signatures $newSuppressionSigs
      Log-Info "Auto-suppressed $($newSuppressionSigs.Count) policy findings for first run of $($meta.FunctionName)."
    }
    else {
      Log-Info "No policy findings to auto-suppress during first run of $($meta.FunctionName)."
    }

    Add-AsciiLine -Line (Get-PolicyAutosetMarker -PolicyTestName $policyTestName -PolicyBaselineVersion $policyBaselineVersion) -Path $script:Config.SuppressSignaturesPath
  }

  $records = @(Invoke-RequiredFindingsValidation -FunctionName $FunctionName -Records $records -RequiredFindings $script:RequiredFindings)

  $records
}

function Convert-TextToLogRecord {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$Text)

  $normalized = ($Text -replace "`r", '')
  $lines = @($normalized -split "`n")
  if (-not $lines -or ($lines.Count -eq 1 -and [string]::IsNullOrWhiteSpace($lines[0]))) {
    return [pscustomobject]@{ Message = ''; Comment = '' }
  }

  $msg = [string]$lines[0]
  $comment = ''
  if ($lines.Count -gt 1) {
    $comment = ($lines | Select-Object -Skip 1) -join "`n"
  }

  [pscustomobject]@{ Message = $msg.Trim(); Comment = $comment.Trim() }
}

function Convert-WarningLikeObjectToLogRecord {
  [CmdletBinding()]
  param([AllowNull()][object]$Value)

  if ($null -eq $Value) { return $null }

  $rawText = if ($Value -is [System.Management.Automation.WarningRecord]) {
    [string]$Value.Message
  }
  else {
    [string]$Value
  }

  $parts = Convert-TextToLogRecord -Text $rawText
  $level = 'warning'
  $msg = $parts.Message
  $comment = $parts.Comment

  if ($parts.Message -match '^\s*\[([a-z]+)\]\s*(.*)$') {
    $candidate = $matches[1].ToLowerInvariant()
    if ($candidate -in @('debug', 'pass', 'info', 'notice', 'warning', 'failure')) {
      $level = $candidate
      $msg = [string]$matches[2]
    }
  }

  $suppressRepeats = $false
  if ($msg -match '^\s*\[SuppressRepeats\]\s*(.*)$') {
    $msg = [string]$matches[1]
    $suppressRepeats = $level -in @('notice', 'warning', 'failure')
  }

  if ([string]::IsNullOrWhiteSpace($msg)) { $msg = '<empty warning message>' }
  [pscustomobject]@{
    Level   = $level
    Msg     = $msg.Trim()
    Comment = $comment
    SuppressRepeats = $suppressRepeats
  }
}

function Invoke-PrettifyWriteWarningMode {
  [CmdletBinding()]
  param([AllowNull()][object[]]$Values)

  Initialize-LogSystem `
    -OutputConsoleMessages $true `
    -HideStr '' `
    -SuppressionFilePath $script:Config.SuppressSignaturesPath `
    -AdditionalSuppressedSignatures @()

  foreach ($item in @($Values)) {
    $record = Convert-WarningLikeObjectToLogRecord -Value $item
    if ($null -eq $record) { continue }
    Log-Msg -Level $record.Level -Msg $record.Msg -Comment $record.Comment
  }
}

#=============================================================================
#
# MAIN CODE
#
#=============================================================================

# This is only helpful during debuging
# (Built-in test files are dot-sourced into the current session, and then tests
# are discovered with a broad Get-Command -Name 'HealthTest-*' . That allows 
# previously loaded functions in the same shell to be picked up. 
# With this command we remove all HealthTest-* functions)
Get-ChildItem Function:\HealthTest-*, Function:\Global:HealthTest-* -ErrorAction SilentlyContinue |
Remove-Item -Force -ErrorAction SilentlyContinue

if ($PrettifyWriteWarning) {
  $allValues = if ($PSBoundParameters.ContainsKey('InputObject')) {
    @($InputObject)
  }
  else {
    @($input)
  }
  Invoke-PrettifyWriteWarningMode -Values $allValues
  return
}

if ($ListAllBuiltInTests) {
  $allBuiltInHealthTestDirectories = @(
    Get-BuiltInHealthTestDirectories -ScriptRoot $PSScriptRoot -IncludeStateChangingTests
  )
  foreach ($healthTestDirectory in $allBuiltInHealthTestDirectories) {
    $importAllBuiltInHealthTestsParams = @{
      HealthTestsPath = $healthTestDirectory
      IncludeAll      = $true
    }
    Get-BuiltInHealthTestScriptsToImport @importAllBuiltInHealthTestsParams |
      ForEach-Object {
        Assert-HealthScriptPath $_.FullName
        . $_.FullName
      }
  }

  $allHealthTests = Get-Command -CommandType Function -Name 'HealthTest-*' -ErrorAction SilentlyContinue |
    Sort-Object -Property Name
  Get-HealthTest $allHealthTests
  return
}

if (Test-Path -LiteralPath $script:Config.RequiredFindingsPath) {
  Assert-HealthScriptPath $script:Config.RequiredFindingsPath
}
$script:RequiredFindings = Read-RequiredFindingsConfig -Path $script:Config.RequiredFindingsPath

# if we were called with -AddWhitelisting or -SetAsRequired we skip some uneeded work to save time
if ((-not $AddWhitelisting) -and (-not $SetAsRequired) -and (-not $DfsrBacklogDomain)) {
    #+-----------------------------------------------------------
    #| Collect system information
    #|

    #     Domain Role                              |
    #  ------------------------------------------- |
    #  Value | Meaning                             |
    #  ----- | ----------------------------------- |
    #  0     | Workstation not joined to a domain  |
    #  1     | Workstation joined to a domain      |
    #  2     | Server not joined to a domain       |
    #  3     | Server joined to a domain           |
    #  4     | Domain controller (non-FSMO)        |
    #  5     | Domain controller (PDC Emulator)    |
    #
    $computerSystem = $null
    $domainRole = 0
    try {
      $computerSystem = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
      if ($null -ne $computerSystem.PSObject.Properties['DomainRole']) {
        $domainRole = $computerSystem.DomainRole
      }
      else {
        Log-Warning "Could not determine host domain role from Win32_ComputerSystem; assuming standalone workstation."
      }
    }
    catch {
      Log-Warning "Could not query Win32_ComputerSystem domain role; assuming standalone workstation."
    }
    #------------------------------------------
    # What type of system are we running on
    #------------------------------------------
    if (-not (Get-Command -Name 'Test-IsVirtualMachine' -CommandType Function -ErrorAction SilentlyContinue)) {
      . (Join-Path -Path $PSScriptRoot -ChildPath 'health-tests\helpers-for-healthtests.ps1')
    }

    if (-not (Get-Command -Name 'Test-IsLaptopOrMobile' -CommandType Function -ErrorAction SilentlyContinue)) {
      . (Join-Path -Path $PSScriptRoot -ChildPath 'health-tests\helpers-for-healthtests.ps1')
    }

    $isHostVM = Test-IsVirtualMachine
    $isHostMobile = Test-IsLaptopOrMobile
    $IsHostInDomain = ($domainRole -in 1, 3, 4, 5)
    $isHostServer = ($domainRole -in 3, 4, 5)
    $isHostDC = ($domainRole -in 4, 5)
    $isHostDnsServer = $null -ne (Get-Service -Name DNS -ErrorAction SilentlyContinue)
    $isHostDhcpServer = ($isHostServer -and (Get-WindowsFeature DHCP -ErrorAction SilentlyContinue).InstallState -eq 'Installed')
    if (-not $RunWithoutElevation) {
      $isHostHyperV = (Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V).State -eq 'Enabled'
    }
    else {
      $isHostHyperV = $false
    }
    $isHostPDC = $false
    $currentDomain = $null
    if ($isHostDC) {
      $isHostPDC = $false
      $domainInfo = $null
      try {
        $domainInfo = [System.DirectoryServices.ActiveDirectory.Domain]::GetCurrentDomain()
        $currentDomain = $domainInfo
        $isHostPDC = (($domainInfo.PdcRoleOwner.Name -replace '[.].*') -eq $env:COMPUTERNAME)
      }
      catch {
        Log-Warning "Could not determine if host is the PDC emulator for its domain."
      }
    }

    $normalizedIpsOfAllDcs = @(
      $IpsOfAllDcs |
      Where-Object { $_ } |
      ForEach-Object { $_.ToString().Trim() } |
      Where-Object { $_ }
    )

    $ipCounts = @{}
    $validIpsList = New-Object System.Collections.Generic.List[string]
    $invalidIps = New-Object System.Collections.Generic.List[string]

    foreach ($ip in $normalizedIpsOfAllDcs) {
      if ($ipCounts.ContainsKey($ip)) { $ipCounts[$ip]++ } else { $ipCounts[$ip] = 1 }

      $parsed = $ip -as [ipaddress]
      $isValidV4 = ($parsed -and ($parsed.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork))

      if ($isValidV4) {
        if (-not $validIpsList.Contains($ip)) {
          [void]$validIpsList.Add($ip)
        }
      }
      else {
        if (-not $invalidIps.Contains($ip)) {
          [void]$invalidIps.Add($ip)
        }
      }
    }

    foreach ($entry in $ipCounts.GetEnumerator() | Where-Object { $_.Value -gt 1 } | Sort-Object Key) {
      Log-Warning "Duplicate IP '$($entry.Key)' provided in -IpsOfAllDcs $($entry.Value) times; using one instance."
    }

    if ($invalidIps.Count -gt 0) {
      throw "Invalid IPv4 value(s) supplied in -IpsOfAllDcs: $($invalidIps -join ', ')"
    }

    $validIpsOfAllDcs = @($validIpsList)
    if ($IsHostInDomain -and $validIpsOfAllDcs.Count -eq 0) {
      Log-failure "Cannot run many domain-related tests because no valid IPv4 addresses were provided in -IpsOfAllDcs. Marking this host as non-domain for test applicability."
      $IsHostInDomain = $false
      $isHostDC = $false
      $isHostPDC = $false
      $currentDomain = $null
    }
    
    # Explicitly created so shared run data is publicly accessible to all health tests,
    # including custom health tests loaded at runtime.
    $Global:GchData = [pscustomobject]@{
      GetCurrentDomain       = $currentDomain
      SkipSlowTests          = $SkipSlowTests
      IpsOfAllDcs            = @($validIpsOfAllDcs)
    }

    #|
    #| Collect system information
    #+-----------------------------------------------------------

    #+-----------------------------------------------------------
    #| Dot source health tests
    #|

    $builtInHealthTestDirectories = @(
      Get-BuiltInHealthTestDirectories -ScriptRoot $PSScriptRoot -IncludeStateChangingTests:$IReallyWantToRunTestsThatChangeState
    )
    foreach ($healthTestDirectory in $builtInHealthTestDirectories) {
      $importBuiltInHealthTestsParams = @{
        HealthTestsPath                = $healthTestDirectory
        HostIsVirtualMachine           = $isHostVM
        HostIsMobile                   = $isHostMobile
        HostIsInDomain                 = $IsHostInDomain
        HostIsServer                   = $isHostServer
        HostIsDomainController         = $isHostDC
        HostIsPrimaryDomainController  = $isHostPDC
        HostIsDnsServer                = $isHostDnsServer
        HostIsDhcpServer               = $isHostDhcpServer
        HostIsHyperV                   = $isHostHyperV
      }
      foreach ($testScript in (Get-BuiltInHealthTestScriptsToImport @importBuiltInHealthTestsParams)) {
        # Workers reuse this verified source list, including after a timeout.
        Assert-HealthScriptPath $testScript.FullName
        $healthTestSources += $testScript.FullName
        . $testScript.FullName
      }
    }
    #|
    #| Dot source health tests
    #+-----------------------------------------------------------

    $allHealthTests = Get-Command -CommandType Function -Name 'HealthTest-*' -ErrorAction SilentlyContinue
}

# Fail if not run as Administrator (elevated)
# None of the functionality that follows is available to non-admins
if ((-not $RunWithoutElevation) -and (-not ([Security.Principal.WindowsPrincipal] `
        [Security.Principal.WindowsIdentity]::GetCurrent() `
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))) {
  Write-Error "This script must be run as Administrator (elevated)."
  exit 1
}

if ($AddWhitelisting ) {
  if (-not $Signature) { throw "You must supply a -Signature" }
  if (-not $ComputerName) { throw "You must supply a -ComputerName" }
  if ($Signature -notmatch '^[0-9A-Fa-f]{8}$') {
    throw "Invalid -Signature: $Signature"
  }
  if ($ComputerName -ne $env:COMPUTERNAME) {
    throw "Running on $($env:COMPUTERNAME) but suppression is for $ComputerName"
  }
  if ($Until) {
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $dt = [datetime]::MinValue
    $ok = [DateTime]::TryParseExact($Until, 'yyyy-MM-dd', $culture, [System.Globalization.DateTimeStyles]::None, [ref]$dt)
    if (-not $ok) { $ok = [DateTime]::TryParse($Until, [System.IFormatProvider]$culture, [System.Globalization.DateTimeStyles]::None, [ref]$dt) }
    if (-not $ok) { throw "Invalid date: `$Until" }
    $line = '{0} UNTIL {1:yyyy-MM-dd} # {2:yyyy-MM-dd HH:mm} # {3}' -f $Signature, $dt, (Get-Date), $Comment
    Add-AsciiLine -Line $line -Path $script:Config.SuppressSignaturesPath
  }
  else {
    $line = "$Signature # $(Get-Date -format yyyy-MM-dd` HH:mm) # $Comment"
    Add-AsciiLine -Line $line -Path $script:Config.SuppressSignaturesPath
  }
  return
}

if ($SetAsRequired) {
  if (-not $Signature) { throw "You must supply a -Signature" }
  if (-not $ComputerName) { throw "You must supply a -ComputerName" }
  if (-not $Test) { throw "You must supply a -Test" }
  if ($Signature -notmatch '^[0-9A-Fa-f]{8}$') {
    throw "Invalid -Signature: $Signature"
  }
  if ($ComputerName -ne $env:COMPUTERNAME) {
    throw "Running on $($env:COMPUTERNAME) but required finding is for $ComputerName"
  }

  Set-RequiredFindingEntry `
    -Path $script:Config.RequiredFindingsPath `
    -TestName $Test `
    -Signature $Signature `
    -Description $Comment
  return
}


if ($DoNothing) { return }

if (-not $OutputConsoleMessages -and -not $OutputObjects) {
  Write-UsageHelp
  return
}

# To reach this line either one or both of these switches where passed:
# -OutputConsoleMessages -OutputObjects

#+-----------------------------------------------------------
#| Initialize globals that lib-generic-tui needs
#|
Initialize-LogSystem `
  -OutputConsoleMessages $OutputConsoleMessages.IsPresent `
  -HideStr $Hide `
  -SuppressionFilePath $script:Config.SuppressSignaturesPath `
  -AdditionalSuppressedSignatures $WhitelistSigs

if ($DfsrBacklogDomain) {
  $collectorScript = Join-Path $PSScriptRoot 'health-tests\HealthTest-DfsrBacklog.ps1'
  Assert-HealthScriptPath $collectorScript
  $healthTestSources += $collectorScript
  . $collectorScript
}

$script:HealthTestWorker = @{
  Context = @{
    Sources = $healthTestSources
    LogLibrary = $healthTestLogLibrary
    Location = (Get-Location).Path
    Variables = @{
      RunWithoutElevation = [bool]$RunWithoutElevation
      SCRIPT_BIN_DIR = $SCRIPT_BIN_DIR
      ROOT_DIR = $ROOT_DIR
      CONFIG_DIR = $CONFIG_DIR
    }
    GchData = if (-not $DfsrBacklogDomain) {
      [pscustomobject]@{
        GetCurrentDomain = $null -ne $currentDomain
        SkipSlowTests = [bool]$SkipSlowTests
        IpsOfAllDcs = @($validIpsOfAllDcs)
      }
    } else {
      $null
    }
  }
}

if ($DfsrBacklogDomain) {
  try {
    Invoke-HealthTestWithPolicyAutoset 'HealthTest-DfsrBacklog'
  }
  finally {
    Stop-HealthTestWorker -Worker $script:HealthTestWorker
  }
  return
}

#|
#|
#+-----------------------------------------------------------
Log-Debug "`$global:GchData" -Comment "$(($global:GchData|Format-List|Out-String).trim())"
$allHealthTestNames = @(
  $allHealthTests |
    Where-Object { $null -ne $_ -and $_.PSObject.Properties['Name'] } |
    ForEach-Object { $_.Name }
)
Log-Debug '$allHealthTests' -comment "$($allHealthTestNames -join ', ')"

Log-info "$((Split-Path $PSCommandPath -Leaf) -replace '.ps1'), ver.$VERSION, Nick Demou, enLogic"
$biosSerialNumber = 'Unknown'
try {
  $bios = Get-CimInstance win32_bios -ErrorAction Stop
  if ($null -ne $bios.PSObject.Properties['serialnumber'] -and $bios.serialnumber) {
    $biosSerialNumber = $bios.serialnumber
  }
}
catch {
}
Log-info "$(Get-Date -format yyyy-MM-dd` HH:mm:ss), Computer: $($env:COMPUTERNAME), S/N: $biosSerialNumber"
Log-Debug "-Hide '$Hide'"
[array]$ExcludeTests = $ExcludeTests |
ForEach-Object { $_ -split '[,\s]+' } |
ForEach-Object { $_.Trim() } |
Where-Object { $_ } |
Sort-Object -Unique
Log-Debug "-ExcludeTests (semicolon separated): $($ExcludeTests -join ';')"
[array]$OnlyTheseTests = $OnlyTheseTests |
ForEach-Object { $_ -split '[,\s]+' } |
ForEach-Object { $_.Trim() } |
Where-Object { $_ }
Log-Debug "-OnlyTheseTests (semicolon separated): $($OnlyTheseTests -join ';')"
Log-Debug "-SkipNonEssentialTests '$SkipNonEssentialTests'"
Log-Debug "-IReallyWantToRunTestsThatChangeState '$IReallyWantToRunTestsThatChangeState'"
Log-Debug "-WhitelistSigs '$WhitelistSigs'"
if ($IReallyWantToRunTestsThatChangeState) {
  Log-Info 'Guarded state-changing built-in health tests are enabled for this run.'
}
$cfg = Get-LogConfig
Log-debug "Final list of suppressed signatures: $((@($cfg.SuppressedSignatures) | Sort-Object -Unique) -join ', ')"

#=============================================================================
#
# START OF TESTS
#
#=============================================================================

if ($OnlyTheseTests) {
  # -OnlyTheseTests
  $valid_cmdlet_name_regex = '^ *[A-Za-z][A-Za-z0-9_-]*[A-Za-z0-9]+ *$'
  $loadedTestsByName = @{}
  $loadedTestsByBaseName = @{}
  $loadedTestsByShortName = @{}
  $selectedBuiltInTests = New-Object System.Collections.Generic.List[string]
  $selectedCustomScripts = New-Object System.Collections.Generic.List[string]
  $allHealthTests | ForEach-Object {
    $loadedTestsByName[$_.Name] = $_.Name
    $meta = Get-HealthTestTagsMetadata -FunctionName $_.Name
    $baseName = "HealthTest-$($meta.TestName)"
    if (-not $loadedTestsByBaseName.ContainsKey($baseName)) {
      $loadedTestsByBaseName[$baseName] = $_.Name
    }
    if (-not $loadedTestsByShortName.ContainsKey($meta.TestName)) {
      $loadedTestsByShortName[$meta.TestName] = $_.Name
    }
  }

  foreach ($item in $OnlyTheseTests) {
    $customScript = Resolve-CustomHealthTestScriptSelection -Selection $item -CustomTestsPath $IncludeTestsFromFolder
    if ($customScript) {
      if ($customScript.FullName -notin $selectedCustomScripts) {
        $selectedCustomScripts.Add($customScript.FullName) | Out-Null
      }
      continue
    }

    if ($item -match $valid_cmdlet_name_regex) {
      $testName = $item.Trim()
      if ($loadedTestsByName.ContainsKey($testName)) {
        if ($loadedTestsByName[$testName] -notin $selectedBuiltInTests) {
          $selectedBuiltInTests.Add($loadedTestsByName[$testName]) | Out-Null
        }
      }
      elseif ($loadedTestsByBaseName.ContainsKey($testName)) {
        if ($loadedTestsByBaseName[$testName] -notin $selectedBuiltInTests) {
          $selectedBuiltInTests.Add($loadedTestsByBaseName[$testName]) | Out-Null
        }
      }
      elseif ($loadedTestsByShortName.ContainsKey($testName)) {
        if ($loadedTestsByShortName[$testName] -notin $selectedBuiltInTests) {
          $selectedBuiltInTests.Add($loadedTestsByShortName[$testName]) | Out-Null
        }
      }
      else {
        Log-Notice "Skipping unavailable test '$testName' (not loaded/applicable on this host)."
      }
    }
    else {
      if ($item -like '*.ps1') {
        Log-Notice "Skipping unavailable custom test script '$item'."
      }
      else {
        Log-Warning "Input '$item' is not a valid cmdlet name."
      }
    }
  }
}
else {
  $selectedBuiltInTests = $allHealthTestNames
}

try {
  foreach ($functionName in $selectedBuiltInTests) {
    Invoke-HealthTestWithPolicyAutoset $functionName
  }

  if ($OnlyTheseTests) {
    foreach ($scriptPath in $selectedCustomScripts) {
      Invoke-CustomHealthTestScript -ScriptPath $scriptPath
    }
  }
  elseif (-not [string]::IsNullOrWhiteSpace($IncludeTestsFromFolder)) {
    Invoke-HealthTestsFromFolder -FolderPath $IncludeTestsFromFolder
  }
}
finally {
  Stop-HealthTestWorker -Worker $script:HealthTestWorker
}
