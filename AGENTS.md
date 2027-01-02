# AGENTS.md

## Coding

Write code for PowerShell 5.1 only. 

Prefer boring code that a reviewer can easily understand. Bias toward simplicity over compactness, cleverness, speed, or elegance.
Make all dependencies as clear as possible.
Avoid splatting unless it makes code substantially clearer.
Avoid backtick line continuations.
Avoid calling external shells/tools.
Avoid using COM objects unless they are obviously read-only.
Avoid clever pipelines if a loop is easier to audit.
Avoid non-ASCII literals in PowerShell source files. Build required Unicode characters with `[char]` or `[char]::ConvertFromUtf32()` so Windows PowerShell 5.1 and GitHub Actions read the source consistently.

Code outside the installer/updater and approved state-changing health tests must not change computer state. Saving useful and temporary files that are not larger than 100MB is OK.

State-changing built-in health tests are allowed only when they are considered highly safe for conventional systems, provide important diagnostic value, live under `health-tests\HealthTests-that-do-change-state`, and are guarded by the non-default `-IReallyWantToRunTestsThatChangeState` switch. Keep ordinary health tests read-only.

### PowerShell collection handling

- Remember that pipeline output can be $null, a scalar, or an array
  depending on the number of results.
- When subsequent code depends on array semantics, capture pipeline
  output with @(...). Pay particular attention to collection concatenation
  with + or +=, indexing, counting, and serialization.
- When testing collection-dependent behavior, consider zero, one,
  and multiple results, including after filtering.
- Do not wrap pipeline output mechanically when scalar behavior is
  intended or when the distinction does not matter.

## Testing

Run tests from the repository root in Windows PowerShell (v5).

1. Fast unit checks:
   ```powershell
   .\tests\run-unit-tests.ps1
   ```
  Runs the Pester suite under [`tests/Unit`](C:/Users/NickDemou/dev/GetComputerHealth/tests/Unit). This is the default check for most code changes.
  This is usually enough for a small pure-unit change.
  Also use it if you add or modify Pester tests.

   `.\tests\run-all-tests.ps1 -Smoke` now includes the repo-wide PowerShell syntax pass automatically.
   You can still run it directly if you only want the parser check:
   ```powershell
   .\scripts\syntax\Test-RepoPowerShellSyntax.ps1
   ```
  It parses all `.ps1` files under the repository, including untracked files, except those under `.git` and `temp`, and caches file timestamps so later runs only re-check changed files.

2. Quick smoke coverage:
  ```powershell
  .\tests\run-all-tests.ps1 -Smoke
  ```
  Runs a small, fast subset intended for quick validation, including the repo-wide PowerShell syntax pass.
  Use this at minimum if you touch installer code, service-path resolution, or machine-environment behavior.

3. Broader integration coverage when the change affects machine-coupled behavior:
   ```powershell
   .\tests\run-all-tests.ps1 -Category Integration
   ```
  Runs machine-coupled checks and standalone test scripts. Use this when changes touch broader runtime behavior, service resolution, installer behavior, or environment-dependent logic.
  
4. Full repo test pass:
  ```powershell
  .\tests\run-all-tests.ps1
  ```
  Runs the full combined test selection, including syntax parsing and ScriptAnalyzer. `.\tests\run-all-tests.ps1 -Detailed` is the same as the full run, but prints extra detail and artifact locations.

## Notes

- Pester 5 or newer must be installed. `.\tests\run-unit-tests.ps1` checks this explicitly.
- Prefer the repo test runners over calling `Invoke-Pester` directly.
- Routine unit, smoke, and integration tests must not enable `-IReallyWantToRunTestsThatChangeState`. Mock guarded operations or use a dedicated test computer when active validation is explicitly required.
- If a full or integration run fails only because of sandbox or host restrictions, report that clearly instead of treating it as a product regression.

## Releases

- When the user requests a release, ask whether they want to run `$gch-compare-findings-live` as a final live regression check, unless they have already made that choice for this release. Wait for their answer before running the release script or pushing release commits. If they opt in, complete the check before those steps.
- Use `.\scripts\release\New-GetComputerHealthRelease.ps1` from the repo root to create a release. It defaults to a minor bump; use `-Part Patch` or `-Part Major` to change the semantic-version part being incremented.
- Use `.\scripts\release\New-GetComputerHealthRelease.ps1 -SkipTests` only when the relevant tests have already passed in the current work session and you want to avoid rerunning the unit and smoke wrappers during release. The release script still validates installation from the release zip.
- A full release can take several minutes because it runs the unit suite, smoke and installer scenarios, and release-zip installation validation. Do not interrupt it merely because output pauses; allow at least 15 minutes unless the script reports a concrete failure.

For minor & major releases verify the "List of Available Tests" in README.md matches what `Get-ComputerHealth -ListAllBuiltInTests` returns. If not, update README.md

- Before minor and major releases, review comments for historical scaffolding left by completed refactors or migrations. Remove comments that only describe how code came to exist, while retaining comments that explain current behavior, compatibility, safety constraints, or active migration logic.
