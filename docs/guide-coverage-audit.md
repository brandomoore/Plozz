# Offline guide coverage audit

This developer tool measures **captured XMLTV sources against a captured lineup**.
It uses the production playlist parser, XMLTV parser and guide matcher. It neither
fetches sources nor changes app matching, source selection, onboarding, artwork or
provider credentials. A successful replay is not proof that every guide is correct,
current today, licensed for redistribution, or available to the app.

The first market is **Canada**. Keep national, local/regional, English/French,
other-language, East/West and time-shifted feeds distinct. Resolution variants can
share a schedule only through the existing matcher. A `market: "CA"` declaration
labels the operator's selected lineup; it **does not filter channels**. Include
uncertain-country entries for review rather than silently dropping them from the
denominator. A Canadian public playlist alone does not prove an exhaustive Canadian
channel inventory: compare it with the authorized provider lineup separately.

## Run

Use an external worktree and the supported Xcode/simulator setup from
[CONTRIBUTING](../.github/CONTRIBUTING.md#tests). The repository root in this section
is the **worktree**, never a main checkout.

1. Place already-authorized local snapshots in `.build/guide-coverage-audit/`.
   Keep this directory private (`0700`), its files `0600`, and out of Git. No
   downloader or credential acquisition is part of this tool.
2. Write `manifest.json` there using the contract below. Filenames must be flat,
   regular, non-symlink files. Every captured snapshot needs exact byte length and
   lowercase SHA-256. Fix evaluation time and language for comparable replays.
3. Run `tools/run-tests.sh FeatureLiveTVCoreTests`, selecting the installed Xcode
   with `DEVELOPER_DIR` and an appropriate simulator with `PLOZZ_SIM_ID` if needed.
   Set `PLOZZ_LOG_DIR` to a new private directory for this invocation, for example
   `$PWD/.build/guide-audit-logs/run-001`, to retain the full `main.log`. Without
   that variable the runner removes its temporary raw log; streamed summaries
   omit the audit's output-path lines.
   This builds and executes project tests on the host/simulator; it is not a
   security sandbox. The audit itself makes no network requests. Normal package
   resolution remains the responsibility of the repository runner.
4. Read the `GUIDE_COVERAGE report=...` line in `$PLOZZ_LOG_DIR/main.log`. Each
   successful replay creates `.build/guide-coverage-audit/reports/<run-id>/` with
   `report.json` and `report.md`. Reports are mode `0600` in a private run directory.
   A missing manifest skips only the opt-in corpus test; synthetic audit tests
   still run. An invalid supplied manifest fails the test rather than skipping.

No output from an older run proves the latest attempt succeeded. Use the path
printed by the successful invocation and retain its `xcresult`, source revision,
local source diff and Xcode version with the report. Byte-identical inputs, fixed
evaluation time/language and the same implementation produce identical report
contents; the output directory's run ID is intentionally unique.

## Manifest version 1

This example is a template, **not a captured coverage result**. Replace byte counts
and hashes with values from your own authorized files. No guide endpoints are
bundled or recommended by this example.

```json
{
  "schemaVersion": 1,
  "market": "CA",
  "evaluatedAt": "2026-01-01T00:00:00Z",
  "preferredLanguage": "en",
  "lineup": {
    "kind": "playlist",
    "capturedAt": "2026-01-01T00:00:00Z",
    "snapshot": {
      "file": "canada.m3u",
      "bytes": 123,
      "sha256": "REPLACE_WITH_64_LOWERCASE_HEX_CHARACTERS"
    }
  },
  "sources": [
    {
      "id": "local-guide",
      "state": "captured",
      "capturedAt": "2026-01-01T00:00:00Z",
      "matchingPolicy": "independent",
      "snapshot": {
        "file": "local-guide.xml.gz",
        "bytes": 456,
        "sha256": "REPLACE_WITH_64_LOWERCASE_HEX_CHARACTERS"
      }
    },
    {
      "id": "provider-guide",
      "state": "failed",
      "capturedAt": "2026-01-01T00:00:00Z",
      "matchingPolicy": "sameAccount",
      "failure": "rateLimited"
    },
    {
      "id": "candidate-guide",
      "state": "notCaptured",
      "matchingPolicy": "independent"
    }
  ]
}
```

To compute a reference locally (no source download):

```bash
python3 - <<'PY'
from pathlib import Path
import hashlib, json
p = Path('.build/guide-coverage-audit/canada.m3u')
data = p.read_bytes()
print(json.dumps({'file': p.name, 'bytes': len(data),
                  'sha256': hashlib.sha256(data).hexdigest()}, indent=2))
PY
```

- `market` is a two-letter uppercase operator scope label, not a location detector.
- `preferredLanguage` is explicit; null/omission disables device-language selection.
- Snapshot files have a combined **256 MiB raw-byte budget**, checked before they
  are read; compressed guides can expand within the production parser's separate
  bounds. At most 1,000,000 channel/source pairs are retained. Oversized corpora
  need separate runs; never sum their stream counts as if they were distinct
  channels or splice their schedules into full-window coverage.
- `sources` is ordered audit priority, at most 32 entries. Source IDs must be unique,
  1–64 ASCII letters, digits, hyphens or underscores. Use neutral, nonsecret labels.
- `captured` requires a snapshot and capture time and forbids `failure`. Both plain
  XMLTV and gzip are accepted by content, not filename extension.
- `failed` requires an attempt time and one of `unavailable`, `authentication`,
  `rateLimited`, `malformed`, `resourceLimit`; it forbids a snapshot. These are
  operator-supplied historical observations, not failures reproduced by replay.
- `notCaptured` has no snapshot, timestamp or failure. It is explicitly unknown.
- `matchingPolicy: "independent"` uses conservative playlist/third-party matching.
  Use this for the locally hosted custom guide unless it genuinely shares the
  provider's identity namespace. `sameAccount` uses the production account reader's
  trusted ID/case/whitespace handling, including exact-spelling preference. Do not
  enable it just to raise the match percentage.
- Optional `provider` selects existing recognition rules (`pluto`, `samsung`,
  `plex`). Omit it for generic Canadian XMLTV. Current named-provider rules include
  US-oriented region restrictions; this audit does not expand them to Canada.
- A playlist may supply `lineup.baseURL` to resolve relative entries exactly as the
  production parser would. It is never fetched or exported. Preserve the original
  origin privately if identity matching depends on it.

### Provider inventory instead of a playlist

Set `lineup.kind` to `channels`, reference a JSON file and omit `baseURL`. This is
an explicitly supplied inventory, not permission to read the app's accounts or
Keychain. For example:

```json
[
  {
    "id": "native-channel-7",
    "name": "Synthetic Maple Toronto HD",
    "guideID": "MapleToronto.ca",
    "guideName": "Synthetic Maple Toronto",
    "country": "CA",
    "language": "en"
  }
]
```

`id` and `name` are required; the other fields and `streamURL` are optional.
Keep stable provider IDs, exact guide IDs and original feed distinctions. If
stream-origin recognition matters, retain `streamURL` privately. The tool exports
neither that URL nor raw IDs/names. Xtream native per-channel API responses are
**not** replayed by this version; only XMLTV snapshots are measured. A provider's
native-EPG coverage must not be inferred from these results.

## Report semantics

- One row per **parsed stream entry**. Playlist entry/skipped counts are retained
  separately so parsing exclusions cannot silently improve the denominator.
- Channel `ordinal` is one-based position in the parsed lineup, not the raw file's
  line number. Join it locally to the parsed inventory. `channelKey` is a stable
  SHA-256 fingerprint of the application channel ID. Fingerprints are identifiers,
  not encryption or an anonymity guarantee.
- Per-source station keys are hashed and accompanied by production match method,
  programme count, airing-now status, covered seconds, gap seconds and longest gap
  for the next 24 hours and seven days. Intervals are half-open and unioned **within
  one source**; overlaps and duplicate listings never inflate coverage.
- Summary availability means **at least one checked source** supplies listings.
  Full-window coverage requires one source to cover the entire window: partial
  feeds are never spliced into a fictional complete schedule.
- `preferredSourceID` is the first source with any listings in the seven-day audit
  window. It is not a simulation of the app's per-request fallback, cache,
  authorization, manual overrides or viewport publication. The report evaluates
  the full supplied lineup; request-subset ambiguity can differ in the app.
- `matchedStationsBySource` counts candidate station identities within each source,
  not unique broadcasters across sources. Same-account alternative ID spellings
  may appear as multiple candidates. Do not advertise this as a verified canonical
  channel count. Cross-source identity reconciliation remains reviewed research.
- Feed date bounds describe the whole XMLTV document, not an individual channel's
  continuous coverage. Capture time is recorded, not a freshness certification.
- Outcome `listings` means some retained programme overlaps the next seven days;
  it does not necessarily mean anything is airing now. `matchedNoListings` means
  an identity matched but no usable programme was retained in that window. It
  does not distinguish stale data from absent or rejected programme records.
- `unmatched` is a production matcher rejection, not proof the station is absent
  worldwide. Ambiguity, regional/feed differences and missing identity metadata
  still require investigation. `failed` and `notCaptured` remain visible even
  when another source succeeds. Cancellation aborts rather than creating a report.
- `evidenceComplete` means all **declared** sources parsed, not that every possible
  source was searched. Every channel missing current listings remains in
  `unresolvedMissingNow`; merely assigning a category does not explain it.

Reports omit raw lineup/channel names, guide IDs, stream/guide URLs, programme
text, custom request headers and error descriptions. Input manifests/snapshots can
still contain private data. Do not upload them or the local ordinal mapping by
default. Review even redacted output before sharing; source labels, hashes and
counts may identify a provider.

## Canada-first investigation loop

Compare provider and public lineups as separate cohorts. For each missing row,
review the exact Canadian feed identity, source capture/parse outcome, matching
method and programme horizon. Retain unverified language/region identities as
unknown. Do not borrow a US, French-language, national or West-coast schedule for
another feed just because its name resembles it.

After separately authorizing live acquisition, capture the local custom XMLTV
service and other agreed sources with request/size limits and source timestamps.
Reconcile unresolved identities with upstream catalogues and guide configurations;
prepare upstream fixes only when identity, availability and permitted use are
verified. Retain evidence and review dates for “no usable guide found among these
checked sources.” No finite audit proves “no guide exists anywhere.”

Channel artwork is a separate optimization track: TMDB, then Wikimedia Commons,
then artwork from the locally hosted custom XMLTV guide. Xtream-provided icons
are excluded from that intended track. This audit does not implement or alter
artwork selection, and icon availability never counts as guide coverage.

## Regression checks

`LiveTVGuideCoverageAuditTests` covers interval unions, boundaries, Canadian feed
separation, variants, stale/future data, empty/unrequested/failed sources,
same-account identity behavior, deterministic redaction and cancellation.
`LiveTVGuideCoverageCorpusTests` exercises playlist and provider-inventory replay,
hash/size validation, missing/traversing/symlink files, contradictory receipts and
private report output. The opt-in entry point is the only corpus-dependent test.

These are offline synthetic correctness checks, not live Canadian coverage, app
presentation, physical-device, network-fetch or upstream-contribution evidence.
