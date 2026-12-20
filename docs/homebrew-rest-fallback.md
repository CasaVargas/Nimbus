# Homebrew bump recovery when GraphQL is rate limited

Nimbus 1.10.2 published successfully, but the tap job hit GitHub's GraphQL rate limit after pushing the cask branch. REST remained available.

Keep the existing release, checksum, version and tap-token guards. Use REST for release metadata, the checksum asset, default branch, audit polling and PR mutations. When the normal open-PR lookup reports a GraphQL rate limit, repeat that read through REST. Other errors must stop the job. Reuse only a matching open PR for this tap, base, branch and commit. Never replay a mutation after a transport failure.

Wait for the GitHub Actions audit on the pushed commit. Missing, pending, skipped or failed audits cannot authorize a merge. Respect other check runs and commit statuses. Squash only the reviewed SHA and remove the remote branch only after a confirmed merge.

Exercise the workflow with simulated CLI responses for normal runs, exhausted GraphQL quota, other API failures, delayed checks, changed heads and refused merges. Run actionlint and the script test suite. Do not publish a release or mutate the tap to test recovery.
