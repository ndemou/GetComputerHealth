<#
.DESCRIPTION
Secure the dedicated C:\IT administration tree before replacing the old updater.
The ACL snapshot is kept outside the installation. File contents do not change.

.MANIFEST
ModifiedTopFolders = acl-history
NewTopFolders = acl-history
#>

$ErrorActionPreference = 'Stop'

#region Generated from scripts/release/common-functions.ps1 - do not edit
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
        # Never share results across different trust policies.
        if ($AdditionalTrustedSids) { $VerifiedPaths = $null }
        if ($null -eq $VerifiedPaths -or -not $VerifiedPaths.Contains("D|$root")) {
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
            $key = if ($isFile) { "F|$current" } else { "D|$current" }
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
            if ($current -eq $root) { $allowedMask = $allowedMask -bor 0x4 }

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
                if ($ace.AceFlags.HasFlag([Security.AccessControl.AceFlags]::InheritOnly)) { continue }
                if ($ace -isnot [Security.AccessControl.CommonAce]) {
                    throw "Unsupported ACL entry in '$current': $($ace.AceType)"
                }
                if ($ace.AceQualifier -eq 'AccessDenied') { continue }
                if ($ace.AceQualifier -ne 'AccessAllowed') {
                    throw "Unexpected ACL entry in '$current': $($ace.AceType)"
                }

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

function Assert-ProtectedFilePath {
    <#
    .SYNOPSIS
    Stops before using a file or directory with an unsafe path.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Directory,
        [Collections.Generic.HashSet[string]]$VerifiedPaths
    )
    $reason = $null
    if (-not (Test-ProtectedFilePath -Path $Path -Directory:$Directory -VerifiedPaths $VerifiedPaths -FailureReason ([ref]$reason))) {
        throw "Cannot use '$Path'. $reason"
    }
}

function New-ProtectedDirectory {
    <#
    .SYNOPSIS
    Creates missing directories with administrator and SYSTEM access only.
    Checks existing directories without changing their permissions.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Collections.Generic.HashSet[string]]$VerifiedPaths
    )

    $ErrorActionPreference = 'Stop'
    if ($Path -notmatch '^[A-Za-z]:\\') { throw "Expected an absolute local path: $Path" }
    $directory = [IO.DirectoryInfo]::new($Path)
    if (-not $directory.Exists) {
        if (-not $directory.Parent) { throw "Cannot create drive root '$Path'." }
        New-ProtectedDirectory -Path $directory.Parent.FullName -VerifiedPaths $VerifiedPaths

        # Set the protected DACL at creation, before writing anything inside.
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetSecurityDescriptorSddlForm('O:BAD:P(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)')
        if ($PSVersionTable.PSEdition -eq 'Core') {
            [IO.FileSystemAclExtensions]::Create($directory, $acl)
        } else {
            $directory.Create($acl)
        }
    }

    $reason = $null
    if (-not (Test-ProtectedFilePath -Path $directory.FullName -Directory -VerifiedPaths $VerifiedPaths -FailureReason ([ref]$reason))) {
        throw "Cannot use directory '$Path'. $reason"
    }
}

function Test-PrivilegedProcess {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return $id.IsSystem -or [Security.Principal.WindowsPrincipal]::new($id).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Initialize-GchAclNative {
    # Set permissions on the same handle that was checked for links. Do not
    # recursively follow paths on the strength of an earlier directory listing.
    if (-not ('GchAclSecurity' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using Microsoft.Win32.SafeHandles;

public static class GchAclSecurity {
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
    const AccessControlSections Sections = AccessControlSections.Owner | AccessControlSections.Access;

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

    static void Visit(string path, Dictionary<string,ulong> inventory, StreamWriter backup) {
        bool dir = (File.GetAttributes(path) & FileAttributes.Directory) != 0;
        ulong id;
        using (var h = Open(path, dir, true, out id)) {
            try {
                if (backup != null) {
                    inventory.Add(path, id);
                    backup.WriteLine(path + "\t" + ReadAcl(h).GetSddlForm(Sections));
                } else {
                    ulong expected;
                    if (!inventory.TryGetValue(path, out expected) || expected != id)
                        throw new IOException("Tree changed during repair: " + path);
                    SetAcl(h, dir ? Folder : FileAcl);
                    var after = ReadAcl(h);
                    if (!IsStrict(after, dir))
                        throw new IOException("ACL verification failed: " + path + " " + after.GetSddlForm(Sections));
                    inventory.Remove(path);
                }
            } catch (Win32Exception error) { throw Failure(path, error.NativeErrorCode); }
            if (dir)
                foreach (string child in Directory.GetFileSystemEntries(path)) Visit(child, inventory, backup);
        }
    }

    static IOException Failure(string path, int code) {
        return new IOException(path + " (Win32 " + code + "): " + new Win32Exception(code).Message);
    }

    public static int Apply(string path, string file) {
        var entries = new Dictionary<string,ulong>(StringComparer.Ordinal);
        using (var output = new StreamWriter(new FileStream(file, FileMode.CreateNew, FileAccess.Write)))
            Visit(path, entries, output);
        int count = entries.Count;
        Visit(path, entries, null);
        if (entries.Count != 0) throw new IOException("Tree changed during repair.");
        return count;
    }
}
'@
    }
}

function Repair-GchITDirectory {
    <#
    .SYNOPSIS
    Migrates the dedicated C:\IT administration tree to Administrators and SYSTEM.
    .DESCRIPTION
    Runs once per computer before a privileged GCH install or update. Saves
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
    Assert-ProtectedFilePath -Path ([IO.Path]::GetDirectoryName($tree)) -Directory
    if (-not (Test-Path -LiteralPath $tree)) { New-ProtectedDirectory $tree }

    $store = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'GetComputerHealth-AclBackups'
    New-ProtectedDirectory $store
    $done = Join-Path $store 'IT-v9.complete'
    if (Test-Path -LiteralPath $done) {
        Assert-ProtectedFilePath $done
        if (Test-ProtectedFilePath $tree -Directory) { return }
        [IO.File]::Delete($done)
    }

    Initialize-GchAclNative
    $backup = Join-Path $store ("IT-{0}.tsv" -f [guid]::NewGuid())
    Write-Host "Securing $tree for Administrators and SYSTEM. Owner and DACL backup: $backup"
    $count = [GchAclSecurity]::Apply($tree, $backup)
    Assert-ProtectedFilePath $tree -Directory
    $record = [IO.File]::Open($done, 'CreateNew', 'Write', 'None')
    $record.Dispose()
    Write-Host "Verified permissions on $count objects under $tree."
}
#endregion Generated functions

try {
    $root = (Get-Location).ProviderPath
    # Release the process working directory handle before reopening the tree.
    [Environment]::CurrentDirectory = [IO.Path]::GetPathRoot($root)
    Repair-GchITDirectory -InstallRoot $root
    # The 8.x migration runner requires a nonempty ModifiedTopFolders list.
    # Record the transition separately from the potentially large data folder.
    $history = Join-Path $root 'acl-history'
    $null = [IO.Directory]::CreateDirectory($history)
    if (Test-PrivilegedProcess) { Assert-ProtectedFilePath $history -Directory }
    $receipt = Join-Path $history ("v9-{0}.txt" -f [guid]::NewGuid())
    [IO.File]::WriteAllText($receipt, "Processed installation root $root at $([datetime]::UtcNow.ToString('o'))")
    Write-Output "PATH_TO_UPDATER=$(Join-Path $root 'bin\Update-GetHealthCode.ps1')"
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 2
}
