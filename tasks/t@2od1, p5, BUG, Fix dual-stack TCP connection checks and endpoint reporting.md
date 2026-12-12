<!-- tat-metadata: {"version":2,"created_at":"2026-11-22T17:37:08.949Z","completions":[]} -->

`Test-NetConnectionFast` can report an IPv4 address in `RemoteAddress` even though it connects by hostname and may use a different address. Verify that reachable IPv4 works when IPv6 is unreachable and report the endpoint actually used.

## References and review notes

- The TCP timeout is tracked in [#94](https://github.com/ndemou/GetComputerHealth/issues/94).
