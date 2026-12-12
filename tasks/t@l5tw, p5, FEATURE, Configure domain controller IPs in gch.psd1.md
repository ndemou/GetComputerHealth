<!-- tat-metadata: {"version":2,"created_at":"2026-11-22T17:37:07.149Z","completions":[]} -->

Store the domain controller IP list in `gch.psd1`. An on-disk format migration can populate the new setting from `cache.IpsOfAllDcs.clixml` if present, then remove the old file.

Example `gch.psd1`:
```pwsh
@{
    AutomaticUpdates = $false
    ShowAsPostponedWindowDays = 15
    IpsOfAllDCs = @('192.0.2.10', '192.0.2.11')
}
```
