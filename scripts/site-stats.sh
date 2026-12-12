#!/usr/bin/env bash
# Prints the numbers the website's download counter shows (site/index.html,
# #stats) as JSON: {"downloads": N, "stars": N}.
#
# The download-badge workflow publishes this as stats.json on the `badges`
# branch, and the page reads it from raw.githubusercontent.com. Visitors then
# never call api.github.com themselves, whose unauthenticated limit (60 requests
# an hour per IP) runs out on shared networks and hid the counter.
#
# Downloads count DMGs only, the same rule as scripts/download-badge.sh (see
# there for why appcast.xml is left out).
#
# Usage: scripts/site-stats.sh [owner/repo]   (needs gh and jq)
set -euo pipefail

repo="${1:-${GITHUB_REPOSITORY:-CasaVargas/Nimbus}}"

downloads=$(gh api "repos/${repo}/releases" --paginate \
  --jq '.[] | select(.draft | not) | .assets[] | select(.name | endswith(".dmg")) | .download_count' \
  | jq -s 'add // 0')
stars=$(gh api "repos/${repo}" --jq '.stargazers_count')

jq -nc --argjson downloads "$downloads" --argjson stars "$stars" \
  '{downloads: $downloads, stars: $stars}'
