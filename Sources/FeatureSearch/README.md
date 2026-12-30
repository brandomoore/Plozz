# FeatureSearch

FeatureSearch presents tvOS search. FeatureSearchCore combines authorized
library, music, studio and discovery results for the platform shells.
TV and mobile wait for one ranking so cards do not move under focus.
Native Mac also presents intermediate library results.

## Candidate retrieval

An access denial from one parallel read can invalidate another successful
read for the same account. Do not publish that account's hits early.
Recheck library visibility and the current query after each lookup.
Recent selections also depend on server users, credential revisions,
hidden libraries, Kids restrictions, offline mode and discovery identity.
The profile ID alone is not a sufficient history key.

Try the literal query before treating a trailing number as a release year.
The number may be part of the title. Keep library exclusions on retries.

Missing spaces and misspellings are different. A joined title can hide
behind weaker hits. A typo retry requires no matching items or people.
In either case the index supplies a spelling, not a result. Confirm the
title through the same account's provider before showing it.

Never send a library-derived spelling to another account or to Seerr.
Discovery may retry a device dictionary correction of the user's input.

## Diagnostic submissions

Enable Share Crash Reports before reproducing and submit before restarting.
The in-memory journal clears on opt-out or restart. It holds up to 32 active
source attempts and the last 32 completed attempts for at most 48 hours.
An empty result, failure and cancellation stay distinct per source even
when another source succeeds.

Use source ordinals and report-local aliases. Exclude queries, titles,
names, account IDs, URLs, credentials and cursor values even with consent.

## Measuring title relevance

With `TMDB_BEARER_TOKEN` set, capture a public reference page set once:

```sh
python3 tools/search-relevance.py capture .build/search-corpus.json
```

Run `SeerServiceTests/SearchRelevanceReferenceTests` on a US-English
simulator with `TEST_RUNNER_PLOZZ_SEARCH_REFERENCE="$PWD/.build/search-corpus.json"`.
Save the build output as `.build/search.log`, then run:

```sh
python3 tools/search-relevance.py report .build/search.log .build/search-corpus.json
```

Separate missing candidates from poorly ranked hits. Reuse the same
snapshot for comparisons. It measures TMDB results, not a private library.
