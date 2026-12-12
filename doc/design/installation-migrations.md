# On-Disk Format Migrations
*(Information for developers only)*

For the full documentation routing table, see [`README.md`](../README.md).

## Local update flow

An interactive command, a scheduled task, or a site-specific wrapper can start an update. A monitoring run also checks for an update before running health tests when updates are enabled.

```text
PowerShell host (interactive or scheduled)
|-- Direct update
|   `-- Update-GetHealthCode.ps1 [same process]
|       |-- Resolve the target release from GitHub or a supplied ZIP
|       |-- Stage and extract the package if an update is needed
|       |-- Apply pending disk-format migrations in version order
|       |   |-- Back up the folders declared by each migration
|       |   |-- powershell.exe -> migrate-to-version-<major>.ps1 [child process]
|       |   |   `-- Apply changes, then return an exit code and updater path
|       |   `-- Record the resulting on-disk format
|       |-- If the updater changed, replace it and invoke the new copy
|       |   `-- Update-GetHealthCode.ps1 [same process, one rerun]
|       |-- Install the remaining release files
|       `-- Record the installed release marker after installation succeeds
`-- Monitoring run, when requested
    `-- Invoke-GetComputerHealth.ps1 [same process]
        |-- Check for a local update (using the updater flow above)
        |-- Invoke the updated launcher once if the installed version changed
        |-- If the local computer is a target
        |   `-- PowerShell computer worker [child process]
        |       `-- Get-ComputerHealth.ps1
        |           `-- PowerShell test worker [child process]
        |               `-- Run the selected tests and any tools they launch
        `-- Generate the report and call Send-Message.ps1 if email is enabled
```

If a migration returns a different existing updater path, the current updater calls that script to continue from the new location. The [launcher execution flow](invoke-getcomputerhealth-flow.md) describes the monitoring and reporting steps.

## What is an On-Disk Format Migration

Sometimes a new version needs more than the expected code changes in `.\bin`. It may also need to work with:

  * different file or directory names or different directory structure (e.g. moving a subfolder from one place to another)
  * different format for some file(s)
  * or a mixture of the above

Examples: We decide to give a folder or file a better name. We decide to switch the format of a configuration file from plain text to PSD1 or JSON.

In that case, the *On-Disk Format* changes, and we invoke an *On-Disk Format Migration* script to perform the change in a controlled, safe manner.

We keep track of the current "version" of the On-Disk Format by recording it in `data\disk-format.psd1`.


## Versioning Rules

`data\disk-format.psd1` contains these two numbers (and the comments):
```
@{
  # This is the major version of the last code release that changed the On-Disk Format
  CurrentDiskFormat = 3
  # This is the major version of the latest code that works fine with the above On-Disk Format
  LatestCompatibleCodeVersion = 4
}
```

The basic rules are these:
  * When the On-Disk Format needs to change, we also increase the code's major version number and both values above (`CurrentDiskFormat`, `LatestCompatibleCodeVersion`).
  * When the code's major version number needs to increase but the On-Disk Format does not need to change, we only increment `LatestCompatibleCodeVersion`.

As a result `LatestCompatibleCodeVersion` is expected to track the installed code's major version. `CurrentDiskFormat` tracks the last applied migration, so it can remain lower when later major releases do not contain a migration.

> NOTE: The code version is declared inside `Get-ComputerHealth.ps1` (in a line like `$VERSION="1.2.3"`).

## Migration Scripts & Migration Manifest

Migration scripts are ps1 files with this path and name: `.\bin\disk-format-migrations\migrate-to-version-V.ps1`. Here, `V` is the On-Disk Format version that will result if the migration script runs successfully.

Migration scripts are invoked by the updater.

Migration scripts begin with this mandatory help-block:
```powershell
<#
.DESCRIPTION

A short description of what the script does (the changes it performs on the On-Disk Format)

.MANIFEST
ModifiedTopFolders = temp, config
# comma separated list of top folders (spaces are ignored)
# List the folders this migration modifies; normal code replacement is separate.
NewTopFolders = foo
#>
```
Modified top folders are top-level installation folders such as `config`, `log`, and similar folders. If a migration may modify a folder itself or any file under it, that folder is considered modified.

The updater does not automatically add `bin` to the manifest's backup list. If a migration itself modifies `bin`, declare it. The updater's later replacement of release files is a separate operation.

Migration scripts must:
  1. Optionally run one or more precondition tests.
    1.1. If the tests reveal that no action is needed, the script must return exit code 1 and emit the message "No migration is needed" as the last line in stdout.
    1.2. If the tests reveal any problem, the script must emit a message explaining the situation in stderr, emit "Migration failed" as the last stderr line, and return exit code 2.
    1.3. If the tests pass, or no tests are defined, code execution proceeds.
  2. Perform the migration
  3. Optionally perform a post-migration verification (throw on failure).
  4. Print this as the last line in stdout "PATH_TO_UPDATER=C:\some\path\to\Update-GetHealthCode.ps1" and return with exit code 0.

The migration script is expected to generate verbose output about the actions it performs. This output is captured by a Start-Transcript controlled by the updater.

## Main Design

The updater is responsible for invoking the scripts that perform On-Disk Format Migrations. It must also make sure their output reaches the log file via Start-Transcript.

The updater must:

1. acquire a mutex so that two updates (and migrations) can never overlap
2. detect the source On-Disk Format version from `data\disk-format.psd1`. If no such file exists, assume CurrentDiskFormat = 4 and LatestCompatibleCodeVersion = 4.
3. determine the target code major version from the release version (`$versionToInstall`) and select the migration scripts that establish the resulting On-Disk Format
4. Decide what to do:
  4.1. If the source On-Disk Format version already matches the target On-Disk Format version, no On-Disk Format Migration is needed.
  4.2. If the target On-Disk Format version is lower than the source On-Disk Format version, that is a format downgrade request and must throw.
  4.3. If the Code Version is lower than the currently installed Code Version, but the required On-Disk Format version is unchanged, that code downgrade is allowed. No On-Disk Format Migration is needed.
  4.4. If the Code Version (CV) is higher than the Current On-Disk Format version (FV), all migration scripts with version (V) such that `FV < V <= CV` must run in ascending order. For each one:
    4.4.1. load the migration manifest from the script and set arrays: $ModifiedTopFolders and $NewTopFolders
    4.4.2. create backups for every modified top folder
    4.4.3. run the selected migrations
    4.4.4. If migration script throws or returns an exit code that reveals a failure:
       4.4.4.1. revert all modified top folders from backups ($ModifiedTopFolders)
       4.4.4.2. delete any new top folders introduced from the migration ($NewTopFolders)
       4.4.4.3. bubble up the exception
    4.4.5. If everything appears to have gone well
       4.4.5.1. persist the final On-Disk Format version in `data\disk-format.psd1`.
       4.4.5.2. release the mutex
       4.4.5.3. hand control to a different existing updater path returned by a successful migration, or continue normal code replacement when the path is unchanged or is the expected destination that has not been staged yet

Migrations are not required to be adjacent. For example, to go from disk format 3 to 11, you may need to run migrations 4, 6, 10, and 11. Skipping versions 5, 7, 8, and 9 is normal because On-Disk Format is tied to the code's major version number, and not every major code version requires a migration.

Backups must be logged. Backups older than 7 days must be deleted; the updater handles this cleanup. Backups are created inside the modified top folder and are named like `config\3-to-4.bak`. That example is a backup of the contents of top folder `config` for a migration from version 3 to version 4. If an existing backup with the same name, meaning the same version transition, is found, it is deleted.

The updater must acquire the named OS mutex `Global\GetComputerHealth-DiskFormatMigration` within a reasonable timeout.

The updater must print at least:
    1. the detected source format
    2. the target format
    3. the backups created
    4. the final persisted format

## Current implementation and limits

`Invoke-DiskFormatMigrations` reads scripts from the extracted release's `disk-format-migrations` folder and runs each one in Windows PowerShell with the installation root as its working directory. It uses the last non-empty stdout line for the exit protocol. An exit code of 1 with `No migration is needed` still advances the format to that migration's version. The final state is saved after all selected migrations complete.

The mutex wait is currently 60 seconds. The implementation does not yet satisfy the full serialization requirement above: it reads `data\disk-format.psd1` before acquiring the mutex and releases the mutex before replacing toolkit files. Do not treat it as a lock covering the entire update. See [the updater implementation](../../Update-GetHealthCode.ps1).

Rollback is scoped to the failing migration's declared folders. Earlier successful migrations are not undone if a later migration fails, although the final format state has not yet been written. Migration scripts therefore need the retry and validation behavior specified below. Existing folders named in `NewTopFolders` are preserved during cleanup; a migration must also declare them in `ModifiedTopFolders` if it may change their existing contents.

The shipped migration scripts also call `Write-Error` in their catch blocks while `$ErrorActionPreference` is `Stop`. That can terminate the script before its final `Migration failed` line and explicit `exit 2`. The updater detects the failed subprocess, but these scripts do not reliably produce the exact failure protocol required above.

## Safety Requirements

Migration design should optimize for pragmatic robustness:

  * safe retry
  * idempotency where possible
  * a clear failure state
  * the ability to resume safely or abort safely
  * human readable logging

The goal is not "revert everything at all costs." The goal is to make progress in small, safe steps and leave the installation in a known, repairable, well-logged state if something fails.

## Rules for Migration Implementations

Each migration implementation should:

  * validate aggressively before mutating
  * apply small ordered steps
  * on failure, either resume safely or leave the installation in a known repairable state
  * only roll back changes that are cheap and unambiguous to undo

Migration implementations should avoid:

  * broad best-effort mutations with unclear step boundaries
  * hidden side effects outside the declared modified top folders
  * complex rollback logic that is harder to trust than forward recovery

## Non-Goals

For simplicity, this design does not allow format downgrades.
