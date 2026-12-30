# Translating Plozz

Get maintainer approval for the design and wording before extraction,
translation, import or snapshot changes. Run this pass when [source copy](localization.md),
comments, plurals or permission prompts change, not simply because a branch
is landing. Never hand-edit or hand-merge catalogs.

## Plan the delta

Choose a fresh path under `.build`. Sync all three apps before planning.
`--reuse-if-unchanged` accepts matching full extraction evidence. Neither
`--platform`, `--no-build`, CI nor the main pre-push hook proves freshness.

```sh
run=.build/l10n-review
python3 tools/l10n-sync.py --reuse-if-unchanged
python3 tools/l10n-sync.py --validate-source
python3 tools/l10n-batches.py plan "$run/batches"
```

For reviewed English corrections to existing keys, use `l10n-import.py`
with `--source-delta`, not a full English import. Supply the catalog hash
from `l10n-export-source.py` as `sourceCatalogSHA256` and ordered `deltaKeys`.
This excludes permission prompts. Replan and review affected translations.

If the plan has zero units and zero batches, skip to **Final checks**.

## Review and import

Follow `manifest.json`. Assign one author per batch and a different reviewer.
Use the session's selected model and effort unless operator policy or an
explicit override says otherwise. Increase the planner budget for an
oversized unit rather than splitting a plural.

- Authors write only the draft. Reviewers check every entry against the
  source and comments, correct it and write a separate reviewed output.
  Include permission prompts. Mac shares iOS's local-network prompt.
- Model output stays `needs_review` after independent review. Reserve
  `translated` for native-speaker corrections.
- The coordinator verifies the completed review and fills the review template
  with actual task IDs, models, efforts, both output hashes and the verdict.
  `l10n-batches.py merge` checks the plan and evidence, not the review quality.

Only the coordinator imports. `l10n-import.py` checks coverage, provenance,
placeholders and plural forms before compiling the catalogs with Apple tools.
Omit `--apply` for a dry run.

```sh
python3 tools/l10n-export-artifacts.py "$run/base"
python3 tools/l10n-batches.py merge "$run/batches/manifest.json" "$run/base" "$run/reviewed"
python3 tools/l10n-import.py "$run/reviewed" --allow-translated-state --require-info-plist --apply
```

## Final checks

Run `tools/l10n-guard.sh`, `python3 tools/l10n-sync.py --check --reuse-if-unchanged`
and the [checks for the change](testing-policy.md). To ship a new language,
include its tag in `AppLanguage.releaseReady` and require passing iOS,
macOS and tvOS builds and the full suite.

Only after review, import where needed and all checks pass, update the
snapshot and verify it:

```sh
python3 tools/l10n-export-source.py "$run/final.json" --missing-for nl --update-snapshot
python3 tools/l10n-export-source.py "$run/check.json" --missing-for nl --check-snapshot
```

Commit the source, catalogs and snapshot together. Fix any `tools/main-landing.py`
failure on the feature branch. Recheck `main` before an authorized landing.
