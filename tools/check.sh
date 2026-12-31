#!/usr/bin/env bash
# Every fast check an agent needs before committing. No build, about 30 seconds.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS-'safe.bareRepository=all'}"
logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

names=() pids=()
run() {
  local name="$1"; shift
  "$@" > "$logs/$name" 2>&1 &
  names+=("$name"); pids+=("$!")
}
run architecture python3 tools/arch-guard.py
run test-hygiene python3 tools/test-hygiene.py
run loading-states python3 tools/ui-state-guard.py
run feature-map python3 tools/feature-map-guard.py
run stale-names python3 tools/stale-names-guard.py
run ratchet python3 tools/ratchet-guard.py
run localization tools/l10n-guard.sh
run string-catalog python3 tools/l10n-sync.py --validate-only

failed=0
if git rev-parse --verify --quiet origin/main >/dev/null; then
  python3 tools/verify-change.py || failed=1
fi
for index in "${!names[@]}"; do
  if wait "${pids[$index]}"; then
    echo "ok    ${names[$index]}"
  else
    failed=1
    echo "FAIL  ${names[$index]}"
    tail -n 25 "$logs/${names[$index]}" | sed 's/^/      /'
  fi
done
exit "$failed"
