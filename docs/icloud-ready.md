# iCloud readiness without storage quotas

Probe iclouddrive with a root listing using the browser's timeout. Skip quota requests during monitor and volume refreshes. A successful live listing, including an empty directory, confirms Ready without a quota and records the last connection. Cached files alone cannot confirm it.

Keep Ready visible during subsequent probes. A completed listing timeout must leave Checking and report a reachability problem. Preserve sign-in failures and the expired-trust pause. Ignore stale probe results after a browser success, a newer probe or removal. Keep normal quota support for other providers.

Verify with focused status, browser and monitor tests and a macOS build.
