<#
.SYNOPSIS
Updates and then runs Get-ComputerHealth locally and/or via PowerShell remoting across multiple target computers, exports CLIXML plus HTML reports, and emails a summary.

.DESCRIPTION
Wraps `.\bin\Get-ComputerHealth.ps1` to support multiple targets (including an AD-derived "all domain servers" set), saves all returned health messages as compressed CLIXML, and optionally emails a report. Reportable findings include unsuppressed messages other than pass/info/debug/help, plus findings whose effective level is postponed.

Per target:
- Checks for updates unless disabled, then executes `.\bin\Get-ComputerHealth.ps1` with `-OutputObjects -OutputConsoleMessages`, the provided filters, and the custom tests folder (`.\config\Custom-HealthTests\`) when present. Remote targets whose embedded version matches the controller skip the updater.
- Passes `-IReallyWantToRunTestsThatChangeState` through only when the caller explicitly supplies it.
- For remote targets, checks basic TCP reachability and if reachable, uses `New-PSSession` to run the tests.
- Allows 60 minutes per computer for connecting, updating the target, and running its health checks.

After collection:
- Archives all messages in `data\all-messages-<timestamp>.clixml.zip` and keeps `temp\last-all-findings.clixml` for inspection.
- For reportable findings, generates `temp\last-interactive-report.html` and an email body in `temp\last-report.html`; the interactive report is attached when email is enabled.
- With no reportable findings, writes an all-clear email body and sends it when email is enabled. An earlier interactive report is not replaced in this case.

Other effects:
- Starts a transcript at `.\log\Invoke-GetHealthDomainComputers-<timestamp>.log`.
- Sends email and may attach the notable-messages HTML report.

Dependencies & execution context:
- Requires `.\bin\lib-write-log-objects.ps1` and `.\bin\reporting.ps1` (dot-sourced), plus the companion health-test files.
- Requires these local scripts to exist and be runnable (locally and on remotes):
  - `.\bin\Update-GetHealthCode.ps1`
  - `.\bin\Get-ComputerHealth.ps1`
  - For email on the controller: `.\bin\Send-Message.ps1` and `.\config\Send-Message.conf` (JSON), or `.\config\Send-Message.psd1` when the legacy JSON file is absent
- Remote execution requires WinRM / PowerShell remoting connectivity and permissions sufficient to create sessions and run the above scripts remotely.

.PARAMETER Computers
Optional list of target hostnames. If omitted, defaults to the local computer.
Accepts whitespace/comma-separated input (e.g. `"srv1,srv2"` or `"srv1 srv2"`).
Special token `ALL_DOMAIN_SERVERS` expands to all AD computer objects with `operatingSystem=*Server*` (optionally excluding some via `-ExcludeServers`).
If discovery fails or returns no servers, the report includes a failure and explicit targets are still checked.
Excluding every discovered server produces an informational finding.

.PARAMETER IpsOfAllDcs
Array of IPv4 addresses for all domain controllers. Passed through to `Get-ComputerHealth.ps1` as `-IpsOfAllDcs`.
When provided, the value is cached to `.\temp\cache.IpsOfAllDcs.clixml`.
When omitted, the script reuses the cached value if that file exists.

.PARAMETER ExcludeServers
One or more hostnames to remove from the `ALL_DOMAIN_SERVERS` expansion.

.PARAMETER Hide
Passed through to Get-ComputerHealth as `-Hide`. Default: `DIP`.

.PARAMETER WhitelistSigs
Passed through to Get-ComputerHealth as suppression signatures for this run (script passes it as `-SuppressSigs`).

.PARAMETER OnlyTheseTests
Passed through to Get-ComputerHealth as `-OnlyTheseTests` (limits which tests run).

.PARAMETER ExcludeTests
Passed through to Get-ComputerHealth as `-ExcludeTests` (skips selected tests).

.PARAMETER IReallyWantToRunTestsThatChangeState
Explicitly enables the separately guarded built-in tests that may make limited computer-state changes, including the active gpupdate and comprehensive DCDIAG tests. They are not loaded or run by default.

.PARAMETER NoUpdate
Skips execution of `.\bin\Update-GetHealthCode.ps1` before running `Get-ComputerHealth.ps1` on each target.

.PARAMETER RunWithoutElevation
Passes `-RunWithoutElevation` through to `Get-ComputerHealth.ps1` on each target, bypassing its normal elevation guard.

.PARAMETER PushUpdate
Requests a warning if no locally cached release zip is available. When updates are enabled, the wrapper automatically pushes a validated cached zip to remote targets with a different embedded version, even without this switch. Matching versions skip updates; otherwise unavailable or mismatched packages fall back to the target updater's normal source resolution.

.PARAMETER SkipSlowTests
Passed through to Get-ComputerHealth to skip tests with high time impact. Alias: `-DebugSkipSlowTests`.

.PARAMETER SkipPolicyTests
Passed through to Get-ComputerHealth to skip tests tagged as policy inventory tests.

.PARAMETER SkipNonEssentialTests
Passed through to Get-ComputerHealth to run only tests tagged `Essential`. Alias: `-Quick`.

.PARAMETER NoSendReport
Suppresses email sending regardless of whether the script is running in an interactive or non-interactive context.
Aliases: `NoSendMessage`, `NoSendMail`.

.PARAMETER SendReport
Forces email sending regardless of whether the script is running in an interactive or non-interactive context.

.NOTES
- In an interactive session, email sending defaults to off.
- In a non-interactive session, email sending defaults to on.
- When you run this script after `Enter-PSSession`, the remote PowerShell host can look non-interactive to the script even though you are typing at an interactive prompt. This behavior is expected; use `-NoSendReport` in that case if you do not want the default email report.
- `-NoSendReport` overrides the default and disables email sending.
- `-SendReport` overrides the default and enables email sending.
- If both switches are supplied, `-NoSendReport` wins. The `SendReports` config key is not read.

.EXAMPLE
# Run against the local computer and export report data; email follows the session default:
.\Invoke-GetComputerHealth.ps1

.EXAMPLE
# Run against all domain servers, excluding one, and keep console noise low:
.\Invoke-GetComputerHealth.ps1 -Computers ALL_DOMAIN_SERVERS -ExcludeServers SRV1 -Hide DIP

.EXAMPLE
# Run the conventional domain scan and explicitly include the guarded state-changing diagnostics:
.\Invoke-GetComputerHealth.ps1 -Computers ALL_DOMAIN_SERVERS -IReallyWantToRunTestsThatChangeState

.EXAMPLE
# Run a small set of tests across domain servers plus a couple of extra targets:
.\Invoke-GetComputerHealth.ps1 -Computers ALL_DOMAIN_SERVERS,APP01,FS01 -OnlyTheseTests HealthTest-ShareReasonableness,HealthTest-ListShares

.NOTES
- AD enumeration for `ALL_DOMAIN_SERVERS` uses `System.DirectoryServices` (LDAP/GC) and DNS SRV lookup to choose a DC if needed.
- Remote targets are executed via PowerShell remoting sessions; ensure WinRM is enabled and reachable (5985/5986) and that `.\bin\` and `.\config\` content exists on the remote machines as referenced.
- Output paths used:
  - Transcript: `.\log\Invoke-GetHealthDomainComputers-<timestamp>.log`
- Data archive: `.\data\all-messages-<timestamp>.clixml.zip`
- Latest findings: `.\temp\last-all-findings.clixml`
- HTML: `.\temp\last-report.html`, `.\temp\last-interactive-report.html`
#>

param(
  [string]$Hide = "DIP",
  [string[]]$WhitelistSigs = @(),
  [string[]]$OnlyTheseTests = @(),
  [string[]]$ExcludeTests = @(),
  [string[]]$ExcludeServers = @(),
  [switch]$IReallyWantToRunTestsThatChangeState,
  [Alias('DebugSkipSlowTests')]
  [switch]$SkipSlowTests,
  [switch]$SkipPolicyTests,
  [Alias('Quick')]
  [switch]$SkipNonEssentialTests,
  [switch]$NoUpdate,
  [switch]$RunWithoutElevation,
  [switch]$PushUpdate,
  [Alias('NoSendMessage', 'NoSendMail')]
  [switch]$NoSendReport,
  [switch]$SendReport,
  [string[]]$IpsOfAllDcs = @(),
  [string[]]$Computers,
  [Parameter(DontShow = $true)]
  [switch]$AlreadyReranAfterUpdate
)

if ($null -ne $Hide) {
  $Hide = ([string]$Hide).ToUpperInvariant()
}

#------------------------------------------------------------------------
# Configuration
#------------------------------------------------------------------------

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

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function New-ProtectedDirectory {
    <#
    .SYNOPSIS
    Creates protected directories with full access for SYSTEM and Administrators.
    Interactive local administrators can browse and read without elevation.
    Checks existing directories without changing their permissions.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Collections.Generic.HashSet[string]]$VerifiedPaths,
        [switch]$RequireNew
    )

    $ErrorActionPreference = 'Stop'
    if ($Path.Length -gt 3) { $Path = $Path.TrimEnd('\') }
    if ($Path -notmatch '^[A-Za-z]:\\' -or $Path.Substring(3) -match '[:/"<>|?*%\x00-\x1f]|[. ](\\|$)' -or
        [IO.Path]::GetFullPath($Path) -ne $Path) {
        throw "Expected a canonical absolute local path: $Path"
    }
    $directory = [IO.DirectoryInfo]::new($Path)
    if ($RequireNew -or -not $directory.Exists) {
        if (-not $directory.Parent) { throw "Cannot create drive root '$Path'." }
        if ($directory.Parent.Parent) {
            New-ProtectedDirectory -Path $directory.Parent.FullName -VerifiedPaths $VerifiedPaths
        } else {
            Assert-ProtectedFilePath -Path $directory.Parent.FullName -Directory -ForChildDirectory -VerifiedPaths $VerifiedPaths
        }

        # Set the protected DACL at creation, before writing anything inside.
        $descriptor = Get-AdminReadDescriptor -Directory
        $bytes = [byte[]]::new($descriptor.BinaryLength)
        $descriptor.GetBinaryForm($bytes, 0)

        # DirectoryInfo.Create silently accepts a concurrent creator. Create
        # only this leaf, with its ACL, and fail even on ERROR_ALREADY_EXISTS.
        if (-not ('ProtectedDirectoryNative' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class ProtectedDirectoryNative {
    [StructLayout(LayoutKind.Sequential)]
    struct SecurityAttributes {
        public int Length;
        public IntPtr Descriptor;
        public int InheritHandle;
    }
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    static extern bool CreateDirectoryW(string path, ref SecurityAttributes attributes);

    public static void Create(string path, byte[] descriptor) {
        var pinned = GCHandle.Alloc(descriptor, GCHandleType.Pinned);
        try {
            var attributes = new SecurityAttributes {
                Length = Marshal.SizeOf(typeof(SecurityAttributes)),
                Descriptor = pinned.AddrOfPinnedObject()
            };
            if (!CreateDirectoryW(path, ref attributes)) {
                int code = Marshal.GetLastWin32Error();
                throw new Win32Exception(code, path + " (Win32 " + code + "): " + new Win32Exception(code).Message);
            }
        } finally { pinned.Free(); }
    }
}
'@
        }
        [ProtectedDirectoryNative]::Create($directory.FullName, $bytes)
        if ($null -ne $VerifiedPaths) { [void]$VerifiedPaths.Remove("D|$($directory.FullName)") }
    }

    $reason = $null
    if (-not (Test-ProtectedFilePath -Path $directory.FullName -Directory -VerifiedPaths $VerifiedPaths -FailureReason ([ref]$reason))) {
        throw "Cannot use directory '$Path'. $reason"
    }
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Initialize-GchAclNative {
    # Set permissions on the same handle that was checked for links. Do not
    # recursively follow paths on the strength of an earlier directory listing.
    if (-not ('GchPathAcl' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using Microsoft.Win32.SafeHandles;

public static class GchPathAcl {
    [StructLayout(LayoutKind.Sequential)]
    struct Info {
        public FileAttributes Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Modified;
        public uint Volume, High, Low, Links, IndexHigh, IndexLow;
    }

    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security,
        uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError=true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle file, out Info info);
    [DllImport("ntdll.dll")]
    static extern int NtSetSecurityObject(SafeFileHandle file, uint parts, byte[] descriptor);
    [DllImport("ntdll.dll")]
    static extern int RtlNtStatusToDosError(int status);

    static readonly RawSecurityDescriptor Folder =
        new RawSecurityDescriptor("O:BAD:P(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)");
    static readonly RawSecurityDescriptor FileAcl =
        new RawSecurityDescriptor("O:BAD:P(A;;FA;;;BA)(A;;FA;;;SY)");

    [DllImport("ntdll.dll")]
    static extern int NtQuerySecurityObject(SafeFileHandle file, uint parts,
        [Out] byte[] descriptor, int length, out int needed);

    public static RawSecurityDescriptor ReadAcl(SafeFileHandle h) {
        // GetSecurityInfo can infer inheritance or protection by comparing
        // legacy ACLs to their parent. Back up the stored owner and DACL.
        int needed;
        var bytes = new byte[1024];
        int status = NtQuerySecurityObject(h, 5, bytes, bytes.Length, out needed);
        if (status == unchecked((int)0xc0000023)) { // STATUS_BUFFER_TOO_SMALL
            bytes = new byte[needed];
            status = NtQuerySecurityObject(h, 5, bytes, bytes.Length, out needed);
        }
        if (status < 0) throw new Win32Exception(RtlNtStatusToDosError(status));
        return new RawSecurityDescriptor(bytes, 0);
    }

    public static bool IsStrict(RawSecurityDescriptor sd, bool dir) {
        var target = dir ? Folder : FileAcl;
        var rules = sd.DiscretionaryAcl;
        var expected = target.DiscretionaryAcl;
        return sd.Owner == target.Owner && (sd.ControlFlags & ControlFlags.DiscretionaryAclProtected) != 0 &&
            rules != null && rules.Count == 2 &&
            ((rules[0] == expected[0] && rules[1] == expected[1]) ||
             (rules[0] == expected[1] && rules[1] == expected[0]));
    }

    public static SafeFileHandle Open(string path, bool dir, bool writable, out ulong id) {
        if (path.EndsWith(".") || path.EndsWith(" ") || Path.GetFullPath(path) != path)
            throw new IOException("Ambiguous name: " + path);
        // OPEN_REPARSE_POINT | BACKUP_SEMANTICS. Do not share delete access.
        uint access = writable ? 0x000e0080u : 0x00020080u;
        var h = CreateFile(path, access, 3, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero);
        try {
            Info i;
            if (h.IsInvalid || !GetFileInformationByHandle(h, out i))
                throw Failure(path, Marshal.GetLastWin32Error());
            if ((i.Attributes & FileAttributes.ReparsePoint) != 0 ||
                dir != ((i.Attributes & FileAttributes.Directory) != 0) || (!dir && i.Links != 1))
                throw new IOException("Link or changed object: " + path);

            id = ((ulong)i.IndexHigh << 32) | i.IndexLow;
            return h;
        } catch { h.Dispose(); throw; }
    }

    public static void SetAcl(SafeFileHandle h, RawSecurityDescriptor target) {
        // Write the owner and protected DACL only on h. Do not trigger
        // Win32 propagation of inheritable rules to existing children.
        var bytes = new byte[target.BinaryLength];
        target.GetBinaryForm(bytes, 0);
        int status = NtSetSecurityObject(h, 0x80000005, bytes);
        if (status < 0) throw new Win32Exception(RtlNtStatusToDosError(status));
    }

    static IOException Failure(string path, int code) {
        return new IOException(path + " (Win32 " + code + "): " + new Win32Exception(code).Message);
    }

    public sealed class Entry {
        public string Path, Before, State;
        public bool Directory, Verified;
        public ulong Id;
        public RawSecurityDescriptor Original, Target;
    }

    // Keep parent handles open during each walk, including the final write.
    // A nonrecursive list is a single chain from the first managed parent
    // to the last target. Recursion starts only at the last target.
    public static List<Entry> Scan(string[] paths, bool recurse) {
        var entries = new List<Entry>();
        Visit(paths[0], paths, 0, recurse, entries, null, false);
        return entries;
    }

    public static void Check(string[] paths, bool recurse, List<Entry> entries, bool apply) {
        var remaining = new Dictionary<string,Entry>(StringComparer.Ordinal);
        foreach (var e in entries) remaining.Add(e.Path, e);
        Visit(paths[0], paths, 0, recurse, null, remaining, apply);
        if (remaining.Count != 0) throw new IOException("An object disappeared during review. Run the check again.");
    }

    static void Visit(string path, string[] paths, int index, bool recurse, List<Entry> inventory,
                      Dictionary<string,Entry> remaining, bool apply) {
        bool dir = (File.GetAttributes(path) & FileAttributes.Directory) != 0;
        Entry entry = null;
        if (remaining != null && !remaining.TryGetValue(path, out entry))
            throw new IOException("Unexpected new object: " + path);
        bool write = apply && entry.Target != null;
        ulong id;
        using (var h = Open(path, dir, write, out id)) {
            try {
                var sd = ReadAcl(h);
                var sddl = sd.GetSddlForm(AccessControlSections.Owner | AccessControlSections.Access);
                if (inventory != null) {
                    inventory.Add(new Entry { Path = path, Directory = dir, Id = id, Original = sd, Before = sddl });
                } else {
                    if (entry.Id != id || entry.Directory != dir || entry.Before != sddl)
                        throw new IOException("Object or ACL changed during review: " + path);
                    if (write) {
                        SetAcl(h, entry.Target);
                        var after = ReadAcl(h);
                        if (after.Owner != entry.Target.Owner ||
                            (after.ControlFlags & ControlFlags.DiscretionaryAclProtected) == 0 ||
                            after.DiscretionaryAcl == null ||
                            after.DiscretionaryAcl.Count != entry.Target.DiscretionaryAcl.Count)
                            throw new IOException("Owner or DACL verification failed: " + path);
                        for (int i = 0; i < after.DiscretionaryAcl.Count; ++i)
                            if (after.DiscretionaryAcl[i] != entry.Target.DiscretionaryAcl[i])
                                throw new IOException("ACL verification failed: " + path);
                        entry.Verified = true;
                        entry.Before = after.GetSddlForm(AccessControlSections.Owner | AccessControlSections.Access);
                    }
                    remaining.Remove(path);
                }
            } catch (Win32Exception error) { throw Failure(path, error.NativeErrorCode); }

            if (index + 1 < paths.Length) {
                if (!dir || Path.GetDirectoryName(paths[index+1]) != path)
                    throw new IOException("Invalid parent: " + path);
                Visit(paths[index+1], paths, index+1, recurse, inventory, remaining, apply);
            } else if (recurse && dir) {
                foreach (string child in Directory.EnumerateFileSystemEntries(path))
                    Visit(child, paths, index, true, inventory, remaining, apply);
            }
        }
    }
}
'@
    }
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Get-GchAclState {
    param($Descriptor, [bool]$Directory)
    if ($null -eq $Descriptor.Owner -or $Descriptor.Owner.Value -notin 'S-1-5-32-544','S-1-5-18') {
        return 'Untrusted owner'
    }
    if (Test-AdminReadAcl -Descriptor $Descriptor -Directory:$Directory) { return 'Ready' }
    if ([GchPathAcl]::IsStrict($Descriptor, $Directory)) { return 'Admin-only' }
    if ($null -eq $Descriptor.DiscretionaryAcl) { return 'Missing DACL' }
    foreach ($ace in $Descriptor.DiscretionaryAcl) {
        if ($ace -is [Security.AccessControl.QualifiedAce] -and $ace.AceQualifier -eq 'AccessAllowed') {
            $sid = $ace.SecurityIdentifier.Value
            if ($sid -eq 'S-1-5-4') { return 'Interactive access without the exact conditional Deny and read policy' }
            if ($sid -notin 'S-1-5-32-544','S-1-5-18') { return "Unexpected access for $sid" }
        }
    }
    return 'Unexpected permissions or inheritance for the administrator-only policy'
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Save-GchAclBackup {
    param($Changes, [string]$Store)
    New-ProtectedDirectory -Path $store
    $backup = Join-Path $store ("Path-{0}.tsv" -f [guid]::NewGuid())
    $writer = [IO.StreamWriter]::new([IO.File]::Open($backup, 'CreateNew', 'Write', 'None'))
    try {
        foreach ($item in $Changes) {
            $writer.WriteLine($item.Path + [char]9 + $item.Before)
        }
    } finally { $writer.Dispose() }
    Assert-ProtectedFilePath -Path $backup
    return $backup
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Invoke-PathSecurityPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Paths,
        [switch]$Recurse,
        [switch]$AutoFix,
        [switch]$WhatIfOnly
    )
    $ErrorActionPreference = 'Stop'
    $parent = [IO.Path]::GetDirectoryName($Paths[0])
    if (-not $parent) { throw 'A drive root cannot be repaired.' }
    # Validate outside the repair scope first. The selected objects may
    # have untrusted owners and ACLs until the handle-based repair finishes.
    $rootChild = $parent -eq [IO.Path]::GetPathRoot($Paths[0])
    $childDirectory = $rootChild -and [IO.Directory]::Exists($Paths[0])
    Assert-ProtectedFilePath -Path $parent -Directory -ForChildDirectory:$childDirectory
    Initialize-GchAclNative
    $store = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'GetComputerHealth-AclBackups'
    if ($store -eq $Paths[0] -or $store.StartsWith($Paths[0] + '\',[StringComparison]::OrdinalIgnoreCase) -or
        $Paths[0].StartsWith($store + '\',[StringComparison]::OrdinalIgnoreCase)) {
        throw 'The target and the ACL backup directory must be separate.'
    }

    $folderAcl = Get-AdminReadDescriptor -Directory
    $fileAcl = Get-AdminReadDescriptor
    $plan = [GchPathAcl]::Scan($Paths, $Recurse.IsPresent)
    if ($childDirectory -and -not $plan[0].Directory) { throw "Expected a directory at '$($Paths[0])'." }
    if ($Recurse -and -not $plan[0].Directory) { throw 'Use -Recurse with a directory.' }
    $repairs = 0
    $changes = @(foreach ($item in $plan) {
        $item.State = Get-GchAclState $item.Original $item.Directory
        if ($item.State -eq 'Ready') { continue }
        if ($item.State -ne 'Admin-only') { $repairs++ }
        $item.Target = if ($item.Directory) { $folderAcl } else { $fileAcl }
        $item
    })
    $target = $Paths[-1]
    $targetIsDirectory = $plan[$Paths.Count - 1].Directory
    if (-not $changes.Count) {
        [GchPathAcl]::Check($Paths, $Recurse.IsPresent, $plan, $false)
        Assert-ProtectedFilePath -Path $target -Directory:$targetIsDirectory
        Write-Host "Secure path. Verified ancestors and $($plan.Count) objects for '$target'. No changes needed."
        return
    }

    Write-Host "Checked $($plan.Count) objects for '$target'. Changes needed on $($changes.Count)."
    $confirmPlan = -not $AutoFix -and ($repairs -or $Recurse)
    $canApply = -not $WhatIfOnly -and (Test-PrivilegedProcess)
    if ($WhatIfOnly -or $confirmPlan) { Show-GchAclPlan $changes -ForApproval:$canApply }
    if ($WhatIfOnly) { Write-Host 'Preview only. No changes made.'; return }
    if (-not $canApply) { throw 'Changes require an elevated session. No changes made.' }
    if ($confirmPlan) {
        try { $answer = Read-Host 'Apply all changes shown above? [y/N]' }
        catch { $answer = '' }
        if ($answer -notin 'y','yes') { Write-Host 'Cancelled. No changes made.'; return }
    }
    Assert-ProtectedFilePath -Path $parent -Directory -ForChildDirectory:$childDirectory
    [GchPathAcl]::Check($Paths, $Recurse.IsPresent, $plan, $false)
    $backup = Save-GchAclBackup $changes $store
    Write-Host "Owner and DACL backup saved to $backup"
    try {
        [GchPathAcl]::Check($Paths, $Recurse.IsPresent, $plan, $true)
        [GchPathAcl]::Check($Paths, $Recurse.IsPresent, $plan, $false)
        Assert-ProtectedFilePath -Path $target -Directory:$targetIsDirectory
        Write-Host "Updated and verified $($changes.Count) objects. Verified the full selection for '$target'."
    } catch {
        $pending = @($changes | Where-Object { -not $_.Verified })
        Write-Warning "Verified $($changes.Count - $pending.Count) changes. Pending or unverified: $($pending.Count). Backup: $backup"
        foreach ($item in ($pending | Select-Object -First 10)) { Write-Warning $item.Path }
        if ($pending.Count -gt 10) { Write-Warning 'Showing only the first 10 pending paths. Run a fresh preview for the full list.' }
        throw
    }
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Repair-GchITDirectory {
    <#
    .SYNOPSIS
    Migrates the dedicated C:\IT administration tree to Administrators and SYSTEM.
    .DESCRIPTION
    Runs once per policy version before a privileged GCH install or update. Saves
    owner and DACL data outside the tree before the first change. A failed
    attempt leaves the backup and no completion record, so it can be retried.
    .PARAMETER InstallRoot
    GCH installation directory, the parent of bin. Other locations are ignored.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InstallRoot)

    $ErrorActionPreference = 'Stop'
    $tree = 'C:\IT'
    $root = $InstallRoot.TrimEnd('\')
    if (-not ($root.Equals($tree, [StringComparison]::OrdinalIgnoreCase) -or
              $root.StartsWith("$tree\", [StringComparison]::OrdinalIgnoreCase))) { return }
    if ([IO.Path]::GetFullPath($root) -cne $root -or $root.Substring(3) -match '[:/*?"<>|%]|[. ](\\|$)') {
        throw "Refusing ambiguous installation path '$root'."
    }
    if (-not (Test-PrivilegedProcess)) { throw "Administrator rights are required for installation under $tree." }
    Assert-ProtectedFilePath -Path ([IO.Path]::GetDirectoryName($tree)) -Directory -ForChildDirectory
    if (-not [IO.Directory]::Exists($tree)) { New-ProtectedDirectory $tree -RequireNew }

    $store = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'GetComputerHealth-AclBackups'
    New-ProtectedDirectory $store
    # Older builds could create admin-only subdirectories after the v1 scan.
    $done = Join-Path $store 'IT-conditional-v2.complete'
    if (Test-Path -LiteralPath $done) {
        Assert-ProtectedFilePath $done
        if (Test-ProtectedFilePath $tree -Directory) {
            $acl = Get-Acl -LiteralPath $tree
            $sd = [Security.AccessControl.RawSecurityDescriptor]::new($acl.GetSecurityDescriptorBinaryForm(), 0)
            if (Test-AdminReadAcl $sd -Directory) { return }
        }
        [IO.File]::Delete($done)
    }

    Invoke-PathSecurityPlan -Paths $tree -AutoFix -Recurse
    $record = [IO.File]::Open($done, 'CreateNew', 'Write', 'None')
    $record.Dispose()
}

# DO NOT EDIT HERE - generated from scripts/release/common-functions.ps1
function Get-PathProtectionSource {
    param([switch]$Health)
    # Transfer the already loaded checks to a worker or remote runspace.
    $names = 'Get-AdminReadDescriptor','Test-AdminReadAcl','Format-FileAccessMask','Test-ProtectedFilePath','Assert-ProtectedFilePath','New-ProtectedDirectory'
    if ($Health) {
        $names += 'Test-PrivilegedProcess','Assert-HealthScriptPath','Initialize-GchAclNative','Get-GchAclState',
            'Save-GchAclBackup','Invoke-PathSecurityPlan','Repair-GchITDirectory'
    }
    $definitions = foreach ($name in $names) {
        (Get-Command -CommandType Function -Name $name -ErrorAction Stop).ScriptBlock.Ast.Extent.Text
    }
    return ($definitions -join [Environment]::NewLine)
}
#endregion Generated functions

$healthVerifiedPaths = $null
if (Test-PrivilegedProcess) {
  if (-not $NoUpdate) { Repair-GchITDirectory -InstallRoot (Split-Path -Parent $PSScriptRoot) }
  $healthVerifiedPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  Assert-HealthScriptPath $PSCommandPath
}

$SCRIPT_BIN_DIR = (Resolve-Path -LiteralPath $PSScriptRoot).Path
$ROOT_DIR = Split-Path -Parent $SCRIPT_BIN_DIR
$CONFIG_DIR = Join-Path $ROOT_DIR 'config'
$TEMP_DIR = Join-Path $ROOT_DIR 'temp'
$DATA_DIR = Join-Path $ROOT_DIR 'data'
$LOG_DIR = Join-Path $ROOT_DIR 'log'
$UPDATE_SCRIPT_PATH = Join-Path $SCRIPT_BIN_DIR 'Update-GetHealthCode.ps1'
$GET_HEALTH_SCRIPT_PATH = Join-Path $SCRIPT_BIN_DIR 'Get-ComputerHealth.ps1'
$LIB_LOG_OBJECTS_PATH = Join-Path $SCRIPT_BIN_DIR 'lib-write-log-objects.ps1'
$IPS_OF_ALL_DCS_CACHE_PATH = Join-Path $TEMP_DIR 'cache.IpsOfAllDcs.clixml'
$GCH_CONFIG_PATH = Join-Path $CONFIG_DIR 'gch.psd1'
$SHOW_AS_POSTPONED_WINDOW_DAYS = 150
$REPORTING_SCRIPT_PATH = Join-Path $SCRIPT_BIN_DIR 'reporting.ps1'
Assert-HealthScriptPath $REPORTING_SCRIPT_PATH
. $REPORTING_SCRIPT_PATH
$script:InvokeTranscriptStarted = $false
#------------------------------------------------------------------------
# Functions
#------------------------------------------------------------------------

function Get-CachedIpsOfAllDcs {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$CachePath
  )

  if (-not (Test-Path -LiteralPath $CachePath -PathType Leaf)) {
    return @()
  }

  try {
    $cachedValue = Import-Clixml -LiteralPath $CachePath -ErrorAction Stop
    return @(
      @($cachedValue) |
        ForEach-Object { [string]$_ } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )
  }
  catch {
    Write-Verbose "Failed reading cached IpsOfAllDcs from '$CachePath': $($_.Exception.Message)"
    return @()
  }
}

function Set-CachedIpsOfAllDcs {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$CachePath,
    [Parameter(Mandatory)][string[]]$IpsOfAllDcs
  )

  $cacheDir = Split-Path -Parent $CachePath
  if (-not [string]::IsNullOrWhiteSpace($cacheDir) -and (-not (Test-Path -LiteralPath $cacheDir -PathType Container))) {
    New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
  }

  @($IpsOfAllDcs) | Export-Clixml -LiteralPath $CachePath -Force
}

function Test-ValidCachedIpv4Address {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$IpAddress)

  $parsedAddress = $null
  if (-not [System.Net.IPAddress]::TryParse($IpAddress, [ref]$parsedAddress)) {
    return $false
  }

  if ($parsedAddress.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
    return $false
  }

  return ($parsedAddress.ToString() -eq $IpAddress)
}

function Normalize-IpsOfAllDcs {
  [CmdletBinding()]
  param(
    [string[]]$IpsOfAllDcs = @(),
    [string]$SourceLabel = 'input'
  )

  $normalizedIps = New-Object System.Collections.Generic.List[string]
  foreach ($value in @($IpsOfAllDcs)) {
    $text = [string]$value
    if ([string]::IsNullOrWhiteSpace($text)) { continue }

    $candidate = $text.Trim()
    if (Test-ValidCachedIpv4Address -IpAddress $candidate) {
      $normalizedIps.Add($candidate)
    } else {
      Write-Warning ("Ignoring invalid IPv4 value from {0}: '{1}'" -f $SourceLabel, $candidate)
    }
  }

  return @($normalizedIps)
}

function Resolve-IpsOfAllDcs {
  [CmdletBinding()]
  param(
    [string[]]$IpsOfAllDcs = @(),
    [switch]$WasProvided,
    [Parameter(Mandatory)][string]$CachePath
  )

  if ($WasProvided) {
    $resolvedIps = @(Normalize-IpsOfAllDcs -IpsOfAllDcs $IpsOfAllDcs -SourceLabel '-IpsOfAllDcs')

    if ($resolvedIps.Count -gt 0) {
      Set-CachedIpsOfAllDcs -CachePath $CachePath -IpsOfAllDcs $resolvedIps
      Write-Verbose "Cached IpsOfAllDcs to '$CachePath'"
    }

    return $resolvedIps
  }

  $cachedIps = @(Normalize-IpsOfAllDcs -IpsOfAllDcs (Get-CachedIpsOfAllDcs -CachePath $CachePath) -SourceLabel "cached IpsOfAllDcs file '$CachePath'")
  if ($cachedIps.Count -gt 0) {
    Set-CachedIpsOfAllDcs -CachePath $CachePath -IpsOfAllDcs $cachedIps
  }
  if ($cachedIps.Count -gt 0) {
    Write-Verbose "Using cached IpsOfAllDcs from '$CachePath'"
  }
  return $cachedIps
}

function Remove-OldInvokeTranscriptLogs {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$LogDir,
    [datetime]$CutoffDate = (Get-Date).AddMonths(-1)
  )

  if (-not (Test-Path -LiteralPath $LogDir -PathType Container)) {
    return
  }

  try {
    $oldLogs = @(
      Get-ChildItem -LiteralPath $LogDir -File -Filter 'Invoke-GetHealthDomainComputers-*.log' -ErrorAction Stop |
        Where-Object { $_.LastWriteTime -lt $CutoffDate }
    )
  } catch {
    Write-Warning ("Failed enumerating old Invoke-GetComputerHealth transcript logs in {0}: {1}" -f $LogDir, $_.Exception.Message)
    return
  }

  foreach ($log in $oldLogs) {
    try {
      Remove-Item -LiteralPath $log.FullName -Force -ErrorAction Stop
    } catch {
      Write-Warning ("Failed deleting old Invoke-GetComputerHealth transcript log '{0}': {1}" -f $log.FullName, $_.Exception.Message)
    }
  }
}

function Start-InvokeTranscript {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Path
  )

  if ($script:InvokeTranscriptStarted) {
    return
  }

  try {
    Start-Transcript -Path $Path -Force -ErrorAction Stop | Out-Null
    $script:InvokeTranscriptStarted = $true
  }
  catch {
    try {
      Stop-Transcript | Out-Null
    }
    catch {
    }

    Start-Transcript -Path $Path -Force -ErrorAction Stop | Out-Null
    $script:InvokeTranscriptStarted = $true
  }
}

function Stop-InvokeTranscript {
  [CmdletBinding()]
  param()

  if (-not $script:InvokeTranscriptStarted) {
    return
  }

  try {
    Stop-Transcript | Out-Null
  }
  catch {
  }
  finally {
    $script:InvokeTranscriptStarted = $false
  }
}

function Read-GchConfigFile {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$Path)

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    return @{}
  }

  try {
    $config = Import-PowerShellDataFile -LiteralPath $Path -ErrorAction Stop
  } catch {
    throw "Failed reading configuration file '$Path': $($_.Exception.Message)"
  }

  if ($null -eq $config) {
    return @{}
  }

  return $config
}

function Test-GchConfigKey {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$Config,
    [Parameter(Mandatory)][string]$Key
  )

  if ($Config -is [hashtable]) {
    return $Config.ContainsKey($Key)
  }

  return ($Config.PSObject.Properties[$Key] -ne $null)
}

function Get-GchConfigValue {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$Config,
    [Parameter(Mandatory)][string]$Key
  )

  if ($Config -is [hashtable]) {
    return $Config[$Key]
  }

  return $Config.$Key
}

function Resolve-GchConfiguredNonNegativeInteger {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$Value,
    [Parameter(Mandatory)][string]$Key
  )

  $text = ([string]$Value).Trim()
  $number = 0
  if (([string]::IsNullOrWhiteSpace($text)) -or (-not [int]::TryParse($text, [ref]$number)) -or ($number -lt 0)) {
    throw "Invalid $Key value in gch.psd1: '$Value'. Use an integer greater than or equal to 0."
  }

  return $number
}

function Resolve-GetComputerHealthRuntimeRoot {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$RootDir)

  $currentMainScript = Join-Path (Join-Path $RootDir 'bin') 'Get-ComputerHealth.ps1'
  if (Test-Path -LiteralPath $currentMainScript -PathType Leaf) {
    return $RootDir
  }

  if ((Split-Path -Leaf $RootDir) -ieq 'Get-ComputerHealth') {
    $legacyRoot = Split-Path -Parent $RootDir
    $legacyMainScript = Join-Path (Join-Path $legacyRoot 'bin') 'Get-ComputerHealth.ps1'
    if (Test-Path -LiteralPath $legacyMainScript -PathType Leaf) {
      return $legacyRoot
    }
  }

  $migratedRoot = Join-Path $RootDir 'Get-ComputerHealth'
  $migratedMainScript = Join-Path (Join-Path $migratedRoot 'bin') 'Get-ComputerHealth.ps1'
  if (Test-Path -LiteralPath $migratedMainScript -PathType Leaf) {
    return $migratedRoot
  }

  return $RootDir
}

function Get-DomainServers {
  [CmdletBinding()]
  param(
    [string]$Domain = $env:USERDNSDOMAIN,
    [switch]$ExcludeDomainControllers,
    [string]$Server,                  # optional: dc01.corp.local
    [switch]$UseGlobalCatalog,        # query GC (3268) if set
    [System.Management.Automation.PSCredential]$Credential
  )

  if (-not $Domain) { throw "No domain detected. Provide -Domain." }

  $results = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)

  # 1) Pick a DC to talk to if not provided
  if (-not $Server) {
    try {
      $srv = Resolve-DnsName -Type SRV ("_ldap._tcp.dc._msdcs.{0}" -f $Domain) -ErrorAction Stop |
      Sort-Object -Property NameTarget -Unique
      $Server = $srv[0].NameTarget.TrimEnd('.')
    }
    catch {
      throw "Failed to resolve SRV records for $Domain. $($_.Exception.Message)"
    }
  }

  # 2) Discover naming context
  try {
    $rootDsePath = if ($UseGlobalCatalog) { "GC://$Server/RootDSE" } else { "LDAP://$Server/RootDSE" }
    $root = New-Object System.DirectoryServices.DirectoryEntry($rootDsePath)
    if ($Credential) {
      $root.Username = $Credential.UserName
      $root.Password = $Credential.GetNetworkCredential().Password
      $root.AuthenticationType = [System.DirectoryServices.AuthenticationTypes]::Secure
    }
    $nc = $root.Properties["defaultNamingContext"][0]
    if (-not $nc) { throw "defaultNamingContext not found." }
  }
  catch {
    throw "Could not bind to RootDSE on $Server ($rootDsePath): $($_.Exception.Message)"
  }

  # 3) Build a searcher
  try {
    $basePath = if ($UseGlobalCatalog) { "GC://$Server/$nc" } else { "LDAP://$Server/$nc" }
    $searchRoot = New-Object System.DirectoryServices.DirectoryEntry($basePath)
    if ($Credential) {
      $searchRoot.Username = $Credential.UserName
      $searchRoot.Password = $Credential.GetNetworkCredential().Password
      $searchRoot.AuthenticationType = [System.DirectoryServices.AuthenticationTypes]::Secure
    }

    $ds = New-Object System.DirectoryServices.DirectorySearcher($searchRoot)
    $ds.PageSize = 1000
    $ds.ServerTimeLimit = [TimeSpan]::FromSeconds(15)
    $ds.ClientTimeout = [TimeSpan]::FromSeconds(30)
    $ds.ReferralChasing = [System.DirectoryServices.ReferralChasingOption]::All
    [void]$ds.PropertiesToLoad.AddRange(@('dNSHostName', 'name', 'operatingSystem', 'userAccountControl', 'primaryGroupID'))

    $dcExclusion = if ($ExcludeDomainControllers) { '(!(primaryGroupID=516))(!(userAccountControl:1.2.840.113556.1.4.803:=8192))' } else { '' }
    $ds.Filter = "(&(objectCategory=computer)(operatingSystem=*Server*)$dcExclusion)"

    foreach ($r in $ds.FindAll()) {
      $dns = $r.Properties['dnshostname']
      $name = $r.Properties['name']
      if ($dns -and $dns[0]) { [void]$results.Add($dns[0]) }
      elseif ($name -and $name[0]) { [void]$results.Add($name[0]) }
    }
  }
  catch {
    throw "LDAP search failed against ${Server}: $($_.Exception.Message)"
  }

  $results
}

function Get-LatestLocalReleaseZip {
  [CmdletBinding()]
  param(
    [string]$CacheDir = $TEMP_DIR,
    [string]$ConfigDir = $CONFIG_DIR,
    [string[]]$Patterns = @('GetComputerHealth-release-*.zip', 'GetComputerHealth-MANUAL-UPDATE-*.zip')
  )

  try {
    $metadataPath = Join-Path $ConfigDir 'Get-ComputerHealth-latest-release-meta.json'
    if (Test-Path -LiteralPath $metadataPath -PathType Leaf) {
      try {
        $metaRaw = Get-Content -LiteralPath $metadataPath -Raw -ErrorAction Stop
        $meta = $metaRaw | ConvertFrom-Json -ErrorAction Stop
        $markerPath = [string]$meta.installedReleaseMarker
        if (
          -not [string]::IsNullOrWhiteSpace($markerPath) -and
          ($markerPath -match '(?i)\.zip$') -and
          (Test-Path -LiteralPath $markerPath -PathType Leaf)
        ) {
          return (Resolve-Path -LiteralPath $markerPath -ErrorAction Stop).Path
        }
      }
      catch {
        # Fall through to cache-based selection.
      }
    }

    $candidates = @()
    foreach ($pattern in $Patterns) {
      $candidates += @(Get-ChildItem -LiteralPath $CacheDir -File -Filter $pattern -ErrorAction SilentlyContinue)
    }
    return ($candidates |
      Sort-Object -Property LastWriteTime -Descending |
      Select-Object -First 1 -ExpandProperty FullName)
  }
  catch {
    return $null
  }
}

function Get-UpdateZipVersionArgument {
  [CmdletBinding()]
  param(
    [string]$ZipPath,
    [string]$FallbackVersion
  )

  if ([string]::IsNullOrWhiteSpace($ZipPath)) {
    return $null
  }

  $zipLeaf = Split-Path -Path $ZipPath -Leaf
  if (-not [string]::IsNullOrWhiteSpace($zipLeaf) -and ($zipLeaf -match '(?i)\bv\d+\.\d+\.\d+\b')) {
    return $null
  }

  if ([string]::IsNullOrWhiteSpace($FallbackVersion)) {
    return $null
  }

  return $FallbackVersion
}

function Get-UpdateZipEmbeddedVersion {
  [CmdletBinding()]
  param(
    [string]$ZipPath,
    [string]$FallbackVersion
  )

  if ([string]::IsNullOrWhiteSpace($ZipPath)) {
    return $null
  }

  $zipLeaf = Split-Path -Path $ZipPath -Leaf
  if (-not [string]::IsNullOrWhiteSpace($zipLeaf) -and ($zipLeaf -match '(?i)\bv(?<Version>\d+\.\d+\.\d+)\b')) {
    return $Matches['Version']
  }

  if ([string]::IsNullOrWhiteSpace($FallbackVersion)) {
    return $null
  }

  return $FallbackVersion
}

function Get-ChildHealthInvocationParameters {
  [CmdletBinding()]
  param(
    [string]$Hide,
    [string[]]$OnlyTheseTests = @(),
    [string[]]$ExcludeTests = @(),
    [string[]]$WhitelistSigs = @(),
    [switch]$IReallyWantToRunTestsThatChangeState,
    [switch]$SkipSlowTests,
    [switch]$SkipPolicyTests,
    [switch]$SkipNonEssentialTests,
    [switch]$RunWithoutElevation,
    [string[]]$IpsOfAllDcs = @(),
    [string]$IncludeTestsFromFolder
  )

  $childParams = @{
    OutputObjects         = $true
    OutputConsoleMessages = $true
    Hide                  = $Hide
    OnlyTheseTests        = @($OnlyTheseTests)
    ExcludeTests          = @($ExcludeTests)
    SuppressSigs          = @($WhitelistSigs)
    SkipSlowTests         = [bool]$SkipSlowTests
    SkipPolicyTests       = [bool]$SkipPolicyTests
    SkipNonEssentialTests = [bool]$SkipNonEssentialTests
    RunWithoutElevation   = [bool]$RunWithoutElevation
    IpsOfAllDcs           = @($IpsOfAllDcs)
  }

  if ($IReallyWantToRunTestsThatChangeState) {
    $childParams['IReallyWantToRunTestsThatChangeState'] = $true
  }

  if (-not [string]::IsNullOrWhiteSpace($IncludeTestsFromFolder)) {
    $childParams['IncludeTestsFromFolder'] = $IncludeTestsFromFolder
  }

  return $childParams
}

function Get-InvokeGetComputerHealthRerunParameters {
  [CmdletBinding()]
  param([Parameter(Mandatory)][hashtable]$BoundParameters)

  $rerunParams = @{}
  foreach ($entry in $BoundParameters.GetEnumerator()) {
    if ($entry.Key -eq 'AlreadyReranAfterUpdate') { continue }
    $rerunParams[$entry.Key] = $entry.Value
  }

  $rerunParams['AlreadyReranAfterUpdate'] = $true
  return $rerunParams
}

function Invoke-SelfAfterUpdate {
  [CmdletBinding()]
  param([Parameter(Mandatory)][hashtable]$BoundParameters)

  $rerunParams = Get-InvokeGetComputerHealthRerunParameters -BoundParameters $BoundParameters

  $powerShellExe = (Get-Process -Id $PID).Path
  if ([string]::IsNullOrWhiteSpace($powerShellExe)) {
    $powerShellExe = 'powershell.exe'
  }

  Assert-HealthScriptPath $PSCommandPath
  & $PSCommandPath @rerunParams
  return
}

#------------------------------------------------------------------------
# MAIN CODE
#------------------------------------------------------------------------

$timestamp = $(get-date -Format 'yyyy-MM-dd_HH.mm')
foreach ($dir in $LOG_DIR, $TEMP_DIR, $DATA_DIR) {
  if ($null -ne $healthVerifiedPaths) {
    New-ProtectedDirectory -Path $dir -VerifiedPaths $healthVerifiedPaths
  } elseif (-not (Test-Path -LiteralPath $dir)) {
    $null = New-Item -ItemType Directory -Path $dir -Force
  }
}
if (Test-Path -LiteralPath $GCH_CONFIG_PATH) { Assert-HealthScriptPath $GCH_CONFIG_PATH }
Remove-OldInvokeTranscriptLogs -LogDir $LOG_DIR

$gchConfig = Read-GchConfigFile -Path $GCH_CONFIG_PATH
if (Test-GchConfigKey -Config $gchConfig -Key 'ShowAsPostponedWindowDays') {
  $SHOW_AS_POSTPONED_WINDOW_DAYS = Resolve-GchConfiguredNonNegativeInteger -Value (Get-GchConfigValue -Config $gchConfig -Key 'ShowAsPostponedWindowDays') -Key 'ShowAsPostponedWindowDays'
}

$localEmbeddedVersion = Get-EmbeddedGetComputerHealthVersion -ScriptPath $GET_HEALTH_SCRIPT_PATH
$localUpdateAlreadyRan = $false
if (-not $NoUpdate) {
  $versionBeforeUpdate = $localEmbeddedVersion
  try {
    write-output "Starting $UPDATE_SCRIPT_PATH"
    Assert-HealthScriptPath $UPDATE_SCRIPT_PATH
    if ($null -ne $healthVerifiedPaths) { $healthVerifiedPaths.Clear() }
    $earlyUpdateOutput = & $UPDATE_SCRIPT_PATH 2>&1 3>&1 4>&1 5>&1 6>&1
    foreach ($item in @($earlyUpdateOutput)) {
      if ($item -is [System.Management.Automation.ErrorRecord]) {
        Write-Error -ErrorRecord $item
        continue
      }

      $text = ([string]$item).Trim()
      if (-not [string]::IsNullOrWhiteSpace($text)) {
        Write-Verbose $text
      }
    }
    $localUpdateAlreadyRan = $true
    $versionAfterUpdate = Get-EmbeddedGetComputerHealthVersion -ScriptPath $GET_HEALTH_SCRIPT_PATH
    $localEmbeddedVersion = $versionAfterUpdate

    if (
      -not $AlreadyReranAfterUpdate -and
      -not [string]::IsNullOrWhiteSpace($versionBeforeUpdate) -and
      -not [string]::IsNullOrWhiteSpace($versionAfterUpdate) -and
      $versionBeforeUpdate -ne $versionAfterUpdate
    ) {
      Write-Host -ForegroundColor Yellow "Get-ComputerHealth was updated from version $versionBeforeUpdate to $versionAfterUpdate. Re-running Invoke-GetComputerHealth.ps1 once."
      # Do not continue in the pre-update process after the updated copy has been invoked.
      Invoke-SelfAfterUpdate -BoundParameters $PSBoundParameters
      return
    }
  }
  catch {
    Write-Warning "Early update check failed: $($_.Exception.Message). Continuing with normal target execution."
  }
}

Start-InvokeTranscript -Path (Join-Path $LOG_DIR "Invoke-GetHealthDomainComputers-$timestamp.log")
try {
Assert-HealthScriptPath $LIB_LOG_OBJECTS_PATH
Assert-HealthScriptPath (Join-Path $SCRIPT_BIN_DIR 'lib-health-test-worker.ps1')
. $LIB_LOG_OBJECTS_PATH
. (Join-Path $SCRIPT_BIN_DIR 'lib-health-test-worker.ps1')
$IpsOfAllDcs = Resolve-IpsOfAllDcs -IpsOfAllDcs $IpsOfAllDcs -WasProvided:$PSBoundParameters.ContainsKey('IpsOfAllDcs') -CachePath $IPS_OF_ALL_DCS_CACHE_PATH

if ($ExcludeServers) {
  $ExcludeServers = $ExcludeServers | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ }
  write-verbose "`$ExcludeServers: $($ExcludeServers -join ';')"
}

if (-not $Computers) {
  $targets = @($env:COMPUTERNAME)
}
else {
  $targets = $Computers | ForEach-Object { $_ -split '[,\s]+' } | ForEach-Object { $_ -replace '\s' } | Where-Object { $_ }
}
$all_messages = @()
$domainServers = @()
if ('ALL_DOMAIN_SERVERS' -in $targets) {
  write-verbose "Adding domain servers"
  try {
    $discovered = @(Get-DomainServers -ErrorAction Stop)
    if ($discovered.Count -eq 0) { throw 'The domain query returned no servers.' }
    $domainServers = @($discovered | ForEach-Object { $_ -replace '[.].*' -replace '\s' } | Where-Object { $_ -notin $ExcludeServers })
    if ($domainServers.Count -eq 0) {
      $all_messages += Log-Info 'All discovered domain servers were excluded by -ExcludeServers.' -Emitter DomainDiscovery
    }
  }
  catch {
    $all_messages += Log-Failure 'Domain discovery failed. Domain server coverage is incomplete.' -Comment $_.Exception.Message -Emitter DomainDiscovery
  }
  $targets = @($targets | Where-Object { $_ -ne 'ALL_DOMAIN_SERVERS' }) + $domainServers
}
$targets = @($targets | Sort-Object)

write-verbose "Targets: $($targets -join ';')"

$hasRemoteTargets = @($targets | Where-Object { $_ -ne $env:COMPUTERNAME }).Count -gt 0
$localReleaseZip = $null
$localReleaseZipVersion = $null
$localReleaseZipEmbeddedVersion = $null
$controllerCanPushUpdate = $false
if ((-not $NoUpdate) -and $hasRemoteTargets) {
  $localReleaseZip = Get-LatestLocalReleaseZip
  if (-not $localReleaseZip) {
    if ($PushUpdate) {
      Write-Warning "-PushUpdate was requested but no local update zip was found (metadata marker or cached zip in ${TEMP_DIR}). Falling back to normal update behavior."
    }
  } else {
    Assert-ProtectedFilePath -Path $localReleaseZip -VerifiedPaths $healthVerifiedPaths
    $localReleaseZipVersion = Get-UpdateZipVersionArgument -ZipPath $localReleaseZip -FallbackVersion $localEmbeddedVersion
    $localReleaseZipEmbeddedVersion = Get-UpdateZipEmbeddedVersion -ZipPath $localReleaseZip -FallbackVersion $localEmbeddedVersion
    if (
      (-not [string]::IsNullOrWhiteSpace($localReleaseZipEmbeddedVersion)) -and
      (-not [string]::IsNullOrWhiteSpace($localEmbeddedVersion)) -and
      ($localReleaseZipEmbeddedVersion -eq $localEmbeddedVersion)
    ) {
      $controllerCanPushUpdate = $true
    }
    else {
      Write-Warning ("Local update zip '{0}' does not match the controller's Get-ComputerHealth version {1}. Falling back to normal remote update behavior." -f $localReleaseZip, $localEmbeddedVersion)
    }
  }
}

# Workers and PSSessions start without the controller's functions or cache.
$pathChecks = Get-PathProtectionSource -Health
if (-not $NoUpdate -and $hasRemoteTargets) {
  Assert-ProtectedFilePath -Path $UPDATE_SCRIPT_PATH -VerifiedPaths $healthVerifiedPaths
}

  # The code to run on the target Computer
  $healthCheckBlock = {
    param([Parameter(Mandatory)][hashtable]$Payload)

    . ([scriptblock]::Create($Payload.PathChecks))
    $healthVerifiedPaths = $null
    if (Test-PrivilegedProcess) {
      $healthVerifiedPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    }

    function Resolve-GetComputerHealthRuntimeRootLocal {
      param([Parameter(Mandatory)][string]$CandidateRootDir)

      $currentMainScript = Join-Path (Join-Path $CandidateRootDir 'bin') 'Get-ComputerHealth.ps1'
      if (Test-Path -LiteralPath $currentMainScript -PathType Leaf) {
        return $CandidateRootDir
      }

      $migratedRoot = Join-Path $CandidateRootDir 'Get-ComputerHealth'
      $migratedMainScript = Join-Path (Join-Path $migratedRoot 'bin') 'Get-ComputerHealth.ps1'
      if (Test-Path -LiteralPath $migratedMainScript -PathType Leaf) {
        return $migratedRoot
      }

      return $CandidateRootDir
    }

    $rootDir = [string]$Payload.RootDir
    $wrapperState = @{}
    if ($Payload.ContainsKey('WrapperState') -and $Payload.WrapperState) {
      $wrapperState = $Payload.WrapperState
    }
    $childHealthParams = @{}
    if ($Payload.ContainsKey('ChildHealthParams') -and $Payload.ChildHealthParams) {
      foreach ($entry in $Payload.ChildHealthParams.GetEnumerator()) {
        $childHealthParams[$entry.Key] = $entry.Value
      }
    }

    $resolvedRootDir = Resolve-GetComputerHealthRuntimeRootLocal -CandidateRootDir $rootDir
    $binDir = Join-Path $resolvedRootDir 'bin'
    $configDir = Join-Path $resolvedRootDir 'config'
    $updateScriptPath = Join-Path $binDir 'Update-GetHealthCode.ps1'
    $getHealthScriptPath = Join-Path $binDir 'Get-ComputerHealth.ps1'
    $logLibPath = Join-Path $binDir 'lib-write-log-objects.ps1'
    $customTestsDir = Join-Path $configDir 'Custom-HealthTests'
    $suppressionFilePath = Join-Path $configDir 'Get-ComputerHealth.sigs-to-suppress.txt'
    $records = New-Object System.Collections.Generic.List[object]
    $showAsPostponedWindowDays = [int]$wrapperState.ShowAsPostponedWindowDays
    $noUpdate = [bool]$wrapperState.NoUpdate
    $pushUpdate = [bool]$wrapperState.PushUpdate
    $updateZipPath = [string]$wrapperState.UpdateZipPath
    $updateZipVersion = [string]$wrapperState.UpdateZipVersion

    $childHealthParams['IncludeTestsFromFolder'] = $customTestsDir

    function Get-HealthSuppressionExpiryMapLocal {
      param(
        [Parameter(Mandatory)][string]$Path,
        [datetime]$Today = (Get-Date).Date
      )

      $map = @{}
      if ([string]::IsNullOrWhiteSpace($Path)) { return $map }
      if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $map }

      $lines = Get-Content -Encoding utf8 -LiteralPath $Path -ErrorAction SilentlyContinue
      foreach ($line in $lines) {
        if ($null -eq $line) { continue }

        $line = ($line -replace '\s+#.*$', '').Trim()
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        if ($line -match '^\[?([0-9A-Fa-f]{8})\]?(?:\s+until\s+(\d{4}-\d{2}-\d{2}))?$') {
          $hash8 = $Matches[1].ToLowerInvariant()

          if ($Matches[2]) {
            try {
              $expiry = [datetime]::ParseExact($Matches[2], 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture).Date
            } catch {
              continue
            }

            if ($Today.Date -le $expiry) {
              $map[$hash8] = $expiry
            } else {
              $map.Remove($hash8)
            }
          } else {
            $map[$hash8] = $null
          }
        }
      }

      return $map
    }

    function Get-HealthEffectiveLevelLocal {
      param(
        [string]$Level,
        [bool]$Suppressed,
        [AllowNull()][object]$SuppressedUntil,
        [int]$ShowAsPostponedWindowDays,
        [datetime]$Today = (Get-Date).Date,
        [string]$SuppressionSource = ''
      )

      $realLevel = ([string]$Level).Trim().ToLowerInvariant()
      if ($Suppressed -and $SuppressionSource -ne 'SuppressRepeats' -and ($null -ne $SuppressedUntil)) {
        $suppressedUntilDate = [datetime]$SuppressedUntil
        $cutoffDate = $Today.Date.AddDays($ShowAsPostponedWindowDays)
        if (($Today.Date -le $suppressedUntilDate.Date) -and ($suppressedUntilDate.Date -le $cutoffDate)) {
          return 'postponed'
        }
      }

      return $realLevel
    }

    if (-not (Test-Path -LiteralPath $logLibPath)) {
      throw "Logging helper file not found: $logLibPath"
    }
    Assert-HealthScriptPath $logLibPath
    . $logLibPath

    if (-not $noUpdate) {
      try {
        Assert-HealthScriptPath $updateScriptPath
        if ($pushUpdate -and $updateZipPath) { Assert-HealthScriptPath $updateZipPath }
        if ($null -ne $healthVerifiedPaths) { $healthVerifiedPaths.Clear() }
        $updateOutput = if ($pushUpdate -and $updateZipPath) {
          if ([string]::IsNullOrWhiteSpace($updateZipVersion)) {
            & $updateScriptPath -UpdateFromZip $updateZipPath 2>&1 3>&1 4>&1 5>&1 6>&1
          } else {
            & $updateScriptPath -UpdateFromZip $updateZipPath -Version $updateZipVersion 2>&1 3>&1 4>&1 5>&1 6>&1
          }
        }
        else {
          & $updateScriptPath 2>&1 3>&1 4>&1 5>&1 6>&1
        }

        foreach ($item in @($updateOutput)) {
          if ($item -is [System.Management.Automation.ErrorRecord]) {
            $comment = ($item | Out-String).Trim()
            $records.Add((Log-Failure "PowerShell error while running Update-GetHealthCode.ps1" -Comment $comment)) | Out-Null
            continue
          }

          $text = ([string]$item).Trim()
          if (-not [string]::IsNullOrWhiteSpace($text)) {
            Write-Verbose $text
          }
        }

        $resolvedRootDir = Resolve-GetComputerHealthRuntimeRootLocal -CandidateRootDir $RootDir
        $binDir = Join-Path $resolvedRootDir 'bin'
        $configDir = Join-Path $resolvedRootDir 'config'
        $getHealthScriptPath = Join-Path $binDir 'Get-ComputerHealth.ps1'
        $customTestsDir = Join-Path $configDir 'Custom-HealthTests'
        $suppressionFilePath = Join-Path $configDir 'Get-ComputerHealth.sigs-to-suppress.txt'
        $childHealthParams['IncludeTestsFromFolder'] = $customTestsDir
      }
      catch {
        $records.Add((Log-Failure "Terminating error while running Update-GetHealthCode.ps1" -Comment (($_ | Out-String).Trim()))) | Out-Null
        return $records
      }
    }

    try {
      Assert-HealthScriptPath $getHealthScriptPath
      if (-not $childHealthParams.ContainsKey('DfsrBacklogDomain') -and
          (Get-Command -Name $getHealthScriptPath -ErrorAction Stop).Parameters.ContainsKey('DeferDfsrBacklog')) {
        $childHealthParams['DeferDfsrBacklog'] = $true
      }
      $healthOutput = & $getHealthScriptPath @childHealthParams 2>&1
      $suppressionExpiryMap = Get-HealthSuppressionExpiryMapLocal -Path $suppressionFilePath

      foreach ($item in @($healthOutput)) {
        if ($item -and $item.PSObject.Properties['DfsrBacklogDomain']) {
          $records.Add($item)
          continue
        }
        if ($item -is [System.Management.Automation.ErrorRecord]) {
          $records.Add((Log-Failure "PowerShell error while running Get-ComputerHealth.ps1" -Comment (($item | Out-String).Trim()))) | Out-Null
          continue
        }

        if ($item -and $item.PSObject.Properties['Level'] -and $item.PSObject.Properties['Message']) {
          $hash = if ($item.PSObject.Properties['Hash']) { [string]$item.Hash } else { '00000000' }
          $suppressed = if ($item.PSObject.Properties['Suppressed']) { [bool]$item.Suppressed } else { $false }
          $suppressionSource = if ($item.PSObject.Properties['SuppressionSource']) { [string]$item.SuppressionSource } elseif ($suppressed) { 'Configured' } else { '' }
          $suppressedUntil = $null
          if ($suppressed -and $suppressionSource -ne 'SuppressRepeats' -and $hash -and $suppressionExpiryMap.ContainsKey($hash.ToLowerInvariant())) {
            $suppressedUntil = $suppressionExpiryMap[$hash.ToLowerInvariant()]
          }
          $level = [string]$item.Level
          $records.Add([pscustomobject]@{
              TimeUtc    = if ($item.PSObject.Properties['TimeUtc']) { $item.TimeUtc } else { $null }
              Computer   = if ($item.PSObject.Properties['Computer']) { [string]$item.Computer } else { $env:COMPUTERNAME }
              Level      = $level
              EffectiveLevel = Get-HealthEffectiveLevelLocal -Level $level -Suppressed:$suppressed -SuppressedUntil $suppressedUntil -ShowAsPostponedWindowDays $showAsPostponedWindowDays -SuppressionSource $suppressionSource
              Hash       = $hash
              Suppressed = $suppressed
              SuppressedUntil = $suppressedUntil
              SuppressRepeats = if ($item.PSObject.Properties['SuppressRepeats']) { [bool]$item.SuppressRepeats } else { $false }
              SuppressionSource = $suppressionSource
              FirstSeenUtc = if ($item.PSObject.Properties['FirstSeenUtc']) { $item.FirstSeenUtc } else { $null }
              LastSeenUtc = if ($item.PSObject.Properties['LastSeenUtc']) { $item.LastSeenUtc } else { $null }
              Message    = [string]$item.Message
              Comment    = if ($item.PSObject.Properties['Comment']) { [string]$item.Comment } else { '' }
              Emitter    = if ($item.PSObject.Properties['Emitter']) { $item.Emitter } else { $null }
            }) | Out-Null
        }
      }
    }
    catch {
      $records.Add((Log-Failure "Terminating error while running Get-ComputerHealth.ps1" -Comment (($_ | Out-String).Trim()))) | Out-Null
    }

    return $records
  }

$computerCheckBlock = {
  param([hashtable]$Run)

  function Get-TcpPortStateFast ($hostname, $ports, $timeout = 100) {
    $tcpobj = @{}; $open = @{}; $requestCallback = $state = $null;
    foreach ($port in $ports) {
      $tcpobj[$port] = New-Object System.Net.Sockets.TcpClient; $null = $tcpobj[$port].BeginConnect($hostname, $port, $requestCallback, $state)
    }
    Start-Sleep -milli $timeOut;
    foreach ($port in $ports) {
      $open = ($tcpobj[$port].Connected); $tcpobj[$port].Close(); [pscustomobject]@{port = $port; open = $open }
    }
  }

  Set-Location -LiteralPath $Run.Location
  $target = $Run.Target
  $healthCheckBlock = [scriptblock]::Create($Run.HealthCheckSource)
  $payload = $Run.Payload
  if ($target -eq $env:COMPUTERNAME) {
    $payload.WrapperState.NoUpdate = $payload.WrapperState.NoUpdate -or $Run.LocalUpdateAlreadyRan
    return (& $healthCheckBlock -Payload $payload)
  }

  if (-not (Get-TcpPortStateFast $target @(5985, 5986, 80, 443, 88, 135, 389, 636, 445, 3268, 3269) | Where-Object { $_.Open })) {
    Write-Host -ForegroundColor Red "  FAILURE: Target $target is unreachable$($Run.UnreachableHint)"
    return [pscustomobject]@{
      Computer   = $target
      Level      = 'failure'
      Hash       = '00000000'
      Suppressed = $false
      Message    = "Target is unreachable$($Run.UnreachableHint)"
      Comment    = ''
      Emitter    = $null
    }
  }

  $session = $null
  try {
    $session = New-PSSession -ComputerName $target -ErrorAction Stop
    $remoteExecutionRoot = Invoke-Command -Session $session -ErrorAction Stop -ScriptBlock {
      param($RootDir, $Checks, $NoUpdate)
      . ([scriptblock]::Create($Checks))
      if (-not $NoUpdate) { Repair-GchITDirectory -InstallRoot $RootDir }
      $resolvedRootDir = $RootDir

      $currentMainScript = Join-Path (Join-Path $resolvedRootDir 'bin') 'Get-ComputerHealth.ps1'
      if (-not (Test-Path -LiteralPath $currentMainScript -PathType Leaf) -and ((Split-Path -Leaf $resolvedRootDir) -ieq 'Get-ComputerHealth')) {
        $legacyRoot = Split-Path -Parent $resolvedRootDir
        $legacyMainScript = Join-Path (Join-Path $legacyRoot 'bin') 'Get-ComputerHealth.ps1'
        if (Test-Path -LiteralPath $legacyMainScript -PathType Leaf) {
          $resolvedRootDir = $legacyRoot
        }
      }

      $remoteBinDir = Join-Path $resolvedRootDir 'bin'
      $remoteTempDir = Join-Path $resolvedRootDir 'temp'
      New-ProtectedDirectory $remoteBinDir
      New-ProtectedDirectory $remoteTempDir
      return $resolvedRootDir
    } -ArgumentList $payload.RootDir, $payload.PathChecks, $payload.WrapperState.NoUpdate

    $remoteEmbeddedVersion = Invoke-Command -Session $session -ScriptBlock {
      param($ExecutionRoot)

      $remoteMainScriptPath = Join-Path (Join-Path $ExecutionRoot 'bin') 'Get-ComputerHealth.ps1'
      if (-not (Test-Path -LiteralPath $remoteMainScriptPath -PathType Leaf)) {
        return ''
      }

      try {
        $content = Get-Content -LiteralPath $remoteMainScriptPath -Raw -ErrorAction Stop
        $match = [regex]::Match($content, '(?m)^\$VERSION\s*=\s*"(?<Version>[^"]+)"')
        if ($match.Success) {
          return $match.Groups['Version'].Value
        }
      }
      catch {
        return ''
      }

      return ''
    } -ArgumentList $remoteExecutionRoot

    $skipTargetUpdate = $payload.WrapperState.NoUpdate
    $localEmbeddedVersion = $Run.LocalEmbeddedVersion
    $pushTargetUpdate = $false
    if (
      (-not $skipTargetUpdate) -and
      (-not [string]::IsNullOrWhiteSpace($localEmbeddedVersion)) -and
      (-not [string]::IsNullOrWhiteSpace([string]$remoteEmbeddedVersion)) -and
      ([string]$remoteEmbeddedVersion).Trim() -eq $localEmbeddedVersion
    ) {
      $skipTargetUpdate = $true
      Write-Verbose ("Skipping updater copy/run on {0} because Get-ComputerHealth version {1} already matches local." -f $target, $localEmbeddedVersion)
    }
    elseif ((-not $skipTargetUpdate) -and $Run.ControllerCanPushUpdate) {
      $pushTargetUpdate = $true
      Write-Verbose ("Pushing validated local update zip to {0} because remote Get-ComputerHealth version '{1}' differs from local version '{2}'." -f $target, ([string]$remoteEmbeddedVersion).Trim(), $localEmbeddedVersion)
    }

    $localUpdaterPath = $Run.UpdateScriptPath
    $remoteUpdaterPath = Join-Path (Join-Path $remoteExecutionRoot 'bin') 'Update-GetHealthCode.ps1'

    if ((-not $skipTargetUpdate) -and (-not (Test-Path -LiteralPath $localUpdaterPath))) {
      throw "Local updater file not found: $localUpdaterPath"
    }

    if (-not $skipTargetUpdate) {
      Invoke-Command -Session $session -ErrorAction Stop -ScriptBlock {
        param($Checks, $Updater, $ZipName)
        . ([scriptblock]::Create($Checks))
        if (Test-Path -LiteralPath $Updater) { Assert-ProtectedFilePath $Updater }
        if ($ZipName) {
          $dir = Join-Path (Split-Path (Split-Path $Updater)) 'temp'
          $zip = Join-Path $dir (Split-Path $ZipName -Leaf)
          if (Test-Path -LiteralPath $zip) { Assert-ProtectedFilePath $zip }
        }
      } -ArgumentList $payload.PathChecks, $remoteUpdaterPath, $payload.WrapperState.UpdateZipPath
      Copy-Item -Path $localUpdaterPath -Destination $remoteUpdaterPath -ToSession $session -Force -ErrorAction Stop
    }

    $remoteZipPath = $null
    $localReleaseZip = $payload.WrapperState.UpdateZipPath
    if ((-not $skipTargetUpdate) -and $pushTargetUpdate -and $localReleaseZip) {
      $remoteZipPath = Join-Path (Join-Path $remoteExecutionRoot 'temp') (Split-Path -Path $localReleaseZip -Leaf)
      Copy-Item -Path $localReleaseZip -Destination $remoteZipPath -ToSession $session -Force -ErrorAction Stop
    }

    $payload.RootDir = $remoteExecutionRoot
    $payload.WrapperState.NoUpdate = $skipTargetUpdate
    $payload.WrapperState.PushUpdate = $pushTargetUpdate
    $payload.WrapperState.UpdateZipPath = $remoteZipPath
    Invoke-Command -Session $session -ScriptBlock $healthCheckBlock -ArgumentList $payload
  }
  finally {
    if ($session) { Remove-PSSession $session }
  }
}

$computerWorker = @{}
$computerTimeout = [timespan]::FromMinutes(60)
$childHealthParams = Get-ChildHealthInvocationParameters -Hide $Hide -OnlyTheseTests $OnlyTheseTests -ExcludeTests $ExcludeTests -WhitelistSigs $WhitelistSigs -IReallyWantToRunTestsThatChangeState:$IReallyWantToRunTestsThatChangeState -SkipSlowTests:$SkipSlowTests -SkipPolicyTests:$SkipPolicyTests -SkipNonEssentialTests:$SkipNonEssentialTests -RunWithoutElevation:$RunWithoutElevation -IpsOfAllDcs $IpsOfAllDcs
Write-host "`n`n`n"
try {
  foreach ($target in $targets) {
    Write-Progress -Activity "Checking $target" -Status 'Running update and health checks'
    if ($targets.Count -gt 1) {
      Write-Host ""
      Write-Host -ForegroundColor DarkGray "Checking " -NoNewline
      Write-Host -ForegroundColor Cyan "$target" -NoNewline
      Write-Host -ForegroundColor DarkGray " at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    }

    $run = @{
      Target = $target
      Location = (Get-Location).Path
      HealthCheckSource = $healthCheckBlock.ToString()
      UpdateScriptPath = $UPDATE_SCRIPT_PATH
      LocalEmbeddedVersion = $localEmbeddedVersion
      LocalUpdateAlreadyRan = $localUpdateAlreadyRan
      ControllerCanPushUpdate = $controllerCanPushUpdate
      UnreachableHint = if ($target -in $domainServers) {
        ' (either it is down or you have a stale entry in your AD)'
      }
      else {
        ' (are you sure a computer with that name exists?)'
      }
      Payload = @{
        PathChecks = $pathChecks
        RootDir = $ROOT_DIR
        WrapperState = @{
          NoUpdate                  = [bool]$NoUpdate
          PushUpdate                = [bool]$PushUpdate
          UpdateZipPath             = $localReleaseZip
          UpdateZipVersion          = $localReleaseZipVersion
          ShowAsPostponedWindowDays = $SHOW_AS_POSTPONED_WINDOW_DAYS
        }
        ChildHealthParams = $childHealthParams
      }
    }

    $timeoutMessage = "Health check for '$target' timed out after $($computerTimeout.TotalMinutes) minutes."
    try {
      $all_messages += Invoke-HealthWorker -Worker $computerWorker -Command $computerCheckBlock -Arguments @($run) -Timeout $computerTimeout -TimeoutMessage $timeoutMessage
    }
    catch {
      if ($_.Exception -is [System.TimeoutException]) {
        $failure = Log-Failure $_.Exception.Message
      }
      else {
        $failure = Log-Failure "Failed running update/health scripts on target $target" -Comment (($_ | Out-String).Trim())
      }
      $failure.Computer = $target
      $all_messages += $failure
    }
    finally {
      Write-Progress -Activity "Checking $target" -Completed
    }
  }
}
finally {
  Stop-HealthTestWorker -Worker $computerWorker
}

$dfsrDomains = @($all_messages | Where-Object { $_ -and $_.PSObject.Properties['DfsrBacklogDomain'] } |
  Select-Object -ExpandProperty DfsrBacklogDomain | Sort-Object -Unique)
if ($dfsrDomains) {
  $all_messages = @($all_messages | Where-Object { $_ -and -not $_.PSObject.Properties['DfsrBacklogDomain'] })
  $collectorHealthParams = Get-ChildHealthInvocationParameters -Hide $Hide -WhitelistSigs $WhitelistSigs -RunWithoutElevation:$RunWithoutElevation
  foreach ($domain in $dfsrDomains) {
    $collectorHealthParams['DfsrBacklogDomain'] = $domain
    $all_messages += & $healthCheckBlock -Payload @{
      PathChecks = $pathChecks
      RootDir = $ROOT_DIR
      WrapperState = @{
        NoUpdate = $true
        ShowAsPostponedWindowDays = $SHOW_AS_POSTPONED_WINDOW_DAYS
      }
      ChildHealthParams = $collectorHealthParams
    }
  }
}

$mailScript = Join-Path $SCRIPT_BIN_DIR 'Send-Message.ps1'
if (Test-Path -LiteralPath $mailScript) { Assert-HealthScriptPath $mailScript }
Invoke-GetComputerHealthReporting `
  -Messages $all_messages `
  -NoSendReport:$NoSendReport `
  -SendReport:$SendReport `
  -Timestamp $timestamp `
  -Targets $targets

}
finally {
  Stop-InvokeTranscript
}
