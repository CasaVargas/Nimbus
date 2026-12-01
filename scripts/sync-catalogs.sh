#!/bin/bash
# Sync the String Catalogs with the strings a Debug build extracted.
#
#   scripts/sync-catalogs.sh [--check] <DerivedData>
#
# Exit 0: catalogs are in sync (or were just written). 1: --check found them out
# of sync. 2: a target has no .stringsdata (build first).
# NIMBUS_CATALOG_ROOT overrides the catalog root (default: the repo's Nimbus/).
set -euo pipefail

check=0
if [ "${1:-}" = "--check" ]; then
  check=1
  shift
fi
if [ $# -ne 1 ]; then
  echo "usage: scripts/sync-catalogs.sh [--check] <DerivedData>" >&2
  exit 64
fi
derived="$1"
root="${NIMBUS_CATALOG_ROOT:-$(cd "$(dirname "$0")/.." && pwd)/Nimbus}"

# "Target|catalog path relative to the root|more catalogs of the same target..."
groups=(
  "Nimbus|Nimbus/Resources/Localizable.xcstrings|Nimbus/Resources/AppShortcuts.xcstrings"
  "FileProviderExtension|FileProviderExtension/Localizable.xcstrings"
  "ShareExtension|ShareExtension/Localizable.xcstrings"
)

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# .stringsdata of the first architecture a target was built for, minus files
# whose source was deleted (a stale build product would resurrect its keys).
live_stringsdata() {
  python3 - "$1" <<'PY'
import json, pathlib, sys
for f in sorted(pathlib.Path(sys.argv[1]).glob("*.stringsdata")):
    try:
        source = json.loads(f.read_text()).get("source", "")
    except ValueError:
        continue
    if source and pathlib.Path(source).exists():
        print(f)
PY
}

# Pass 1: gather inputs for every target before touching anything.
index=0
for group in "${groups[@]}"; do
  IFS='|' read -r -a parts <<<"$group"
  target="${parts[0]}"
  objects="$derived/Build/Intermediates.noindex/Nimbus.build/Debug/$target.build/Objects-normal"
  archdir=""
  if [ -d "$objects" ]; then
    for candidate in "$objects"/*/; do
      if ls "$candidate"*.stringsdata >/dev/null 2>&1; then
        archdir="${candidate%/}"
        break
      fi
    done
  fi
  if [ -z "$archdir" ]; then
    echo "No .stringsdata for $target under $objects. Build Debug with -derivedDataPath first." >&2
    exit 2
  fi
  data=()
  while IFS= read -r line; do data+=("$line"); done < <(live_stringsdata "$archdir")
  mkdir -p "$work/$index"
  args=()
  for rel in "${parts[@]:1}"; do
    cp "$root/$rel" "$work/$index/$(basename "$rel")"
    args+=("$work/$index/$(basename "$rel")")
  done
  for f in ${data[@]+"${data[@]}"}; do args+=(--stringsdata "$f"); done
  xcrun xcstringstool sync "${args[@]}"
  index=$((index + 1))
done

# Pass 2: compare (and, unless --check, write back).
changed=0
index=0
for group in "${groups[@]}"; do
  IFS='|' read -r -a parts <<<"$group"
  for rel in "${parts[@]:1}"; do
    new="$work/$index/$(basename "$rel")"
    if ! cmp -s "$root/$rel" "$new"; then
      changed=1
      if [ "$check" -eq 1 ]; then
        echo "$rel is out of sync:"
        python3 - "$root/$rel" "$new" <<'PY'
import json, sys
old = json.load(open(sys.argv[1]))["strings"]
new = json.load(open(sys.argv[2]))["strings"]
for k in sorted(new.keys() - old.keys()):
    print(f"  + {k}")
for k in sorted(old.keys() - new.keys()):
    print(f"  - {k}")
for k in sorted(old.keys() & new.keys()):
    if old[k] != new[k]:
        print(f"  ~ {k}")
PY
      else
        cp "$new" "$root/$rel"
        echo "updated $rel"
      fi
    fi
  done
  index=$((index + 1))
done

if [ "$check" -eq 1 ] && [ "$changed" -eq 1 ]; then
  echo "Run: scripts/sync-catalogs.sh <DerivedData> after a build, and commit the catalogs."
  exit 1
fi
exit 0
