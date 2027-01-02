#!/usr/bin/env bash
# Fast checks before commit; --portable needs no Apple toolchain.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS-'safe.bareRepository=all'}"
if (( $# > 1 )) || [[ $# == 1 && "$1" != --ci && "$1" != --portable ]]; then
  echo "Usage: tools/check.sh [--ci|--portable]" >&2
  exit 2
fi
mkdir -p .build/ci-scratch || exit 1
logs="$(mktemp -d)" || exit 1
trap 'rm -rf "$logs"' EXIT

names=() pids=()
run() {
  local name="$1"; shift
  "$@" > "$logs/$name" 2>&1 &
  names+=("$name"); pids+=("$!")
}
if [[ $# == 1 ]]; then
  if ! git ls-files -z -- 'Sources/*.swift' 'Tests/*.swift' 'App/*.swift' 'Widgets/*.swift' 'TopShelf/*.swift' |
       xargs -0 -n 350 -P 3 swiftc -frontend -parse; then
    echo "FAIL  swift-syntax" >&2
    exit 1
  fi
  echo "ok    swift-syntax"
fi
run architecture python3 tools/arch-guard.py
run test-hygiene python3 tools/test-hygiene.py
run loading-states python3 tools/ui-state-guard.py
run feature-map python3 tools/feature-map-guard.py
run stale-names python3 tools/stale-names-guard.py
run ratchet python3 tools/ratchet-guard.py
run settings-search tools/check-settings-search.sh
run localization tools/l10n-guard.sh
run string-catalog python3 tools/l10n-sync.py --validate-only

if [[ $# == 1 ]]; then
  run snapshot python3 tools/l10n-export-source.py .build/ci-scratch/plozz-l10n-delta.json --missing-for nl --check-snapshot
  run package-shards python3 tools/ci-shards.py package --count 3 --verify
  run focus-shards python3 tools/ci-shards.py focus --count 2 --verify
  run tooling python3 -m unittest tools/tests/test_{feature_map_guard,prose_guards,run_test_bundles,ui_state_guard,device_timing_diff,subtitle_frame_probe}.py
fi
if [[ "${1:-}" == --portable ]]; then
  run pipeline python3 -m unittest tools.tests.test_ci_pipeline.WorkflowTests tools.tests.test_ci_pipeline.AggregateTests
fi
if [[ "${1:-}" == --ci ]]; then
  run xcresult python3 -m unittest tools/tests/test_xcresult_summary.py
  run pipeline python3 -m unittest tools/tests/test_{ci_simulator,ci_pipeline,prune_merged_branches,main_landing}.py
  run release python3 -m unittest tools/tests/test_{l10n_*,validation_scopes,release_notes*,package_storage,unsigned_ipa,fastlane_pipeline}.py
  run iptv python3 -m unittest tools/tests/test_iptv_{lab,media,compare}.py
fi

failed=0
for index in "${!names[@]}"; do
  if wait "${pids[$index]}"; then
    echo "ok    ${names[$index]}"
    if [[ $# == 1 ]]; then
      grep -E '^Ran [0-9]+ tests|^OK|^Settings search coverage:' "$logs/${names[$index]}" || true
    fi
  else
    failed=1
    echo "FAIL  ${names[$index]}"
    sed 's/^/      /' "$logs/${names[$index]}"
  fi
done
exit "$failed"
