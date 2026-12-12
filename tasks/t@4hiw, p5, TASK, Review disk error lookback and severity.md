<!-- tat-metadata: {"version":2,"created_at":"2026-11-22T17:37:08.763Z","completions":[]} -->

Decide whether disk errors in `HealthTest-SeriousRecentEventLogs` need a 48-hour lookback or `FAILURE` severity. The check reads recent System log errors from `disk`, `Ntfs`, and `stornvme`. The existing test uses a 24-hour default and `WARNING` for these findings.
