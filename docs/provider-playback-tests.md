# Real-server playback checks

Playback can change resume state. Use [dedicated accounts](features/README.md#live-test-setup)
and private evidence. Run alone: the provider runner moves `Plozz.xcodeproj`
temporarily. Set `PLATFORM` to `iOS` or `tvOS` and `SIM` to an owned simulator
UDID. Shut down simulators you start.

## Run

With FFmpeg, run `python3 tools/generate-playback-fixture.py`. Import the
movie on each test server. Fill in the [example](../tools/provider-playback.example.json)
outside Git as `CONFIG` (0600). The runner stages Keychain credentials for
every listed server, even with `--providers`. Remove unrelated entries.
Use `h264`. Add `hevc` only with server encoding and hardware decode support,
never for Silo. Silo needs a JSON-encoded `SiloCredential` valid throughout
the run. The test won't rotate it.

```sh
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
runner=tools/run-provider-playback-tests.py
providers=jellyfin,plex,emby,silo
python3 "$runner" --sim-id "$SIM" --platform "$PLATFORM" --config "$CONFIG" --providers "$providers"
```

Narrow `providers` to match the configuration. Without live servers, replace
`--config "$CONFIG"` with `--self-test` for harness tests or `--fixture-self-test`
for loopback playback. Neither verifies a real encoder. `--timeout` bounds
xcodebuild to 60–3600 seconds (default 1200).

Check `.build/provider-playback-tests/<run>/result.json` for `real-provider-playback`,
decoded frames, PCM samples and cleanup. Muted decoding doesn't verify speaker
output. After interruption, set `RUN` to the exact retained directory. Retry
only its encoding leases. Check for leftover `*.token` files after a hard kill.

```sh
python3 "$runner" --config "$CONFIG" --providers "$providers" --recover-run "$RUN"
```

## Cinema Preview checks

```sh
tools/generate-project.sh
python3 tools/run-cinema-preview-tests.py --sim-id "$SIM" --platform "$PLATFORM" \
  --broker-adapter "$PRIVATE_ADAPTER" --cases plozz-sftp,mixed
```

Omit `--cases` for all supported cases. The Xcode `--timeout` range is
60–7200 seconds, default 2400. Server queues need a playable intro or trailer
on Plex or Jellyfin. For Plozz picks, supply a distinct recent unwatched movie
with a trailer (`Trailers/Preview.mp4` inside its folder on shares). `mixed`
plays an SFTP trailer before a Jellyfin feature. `automatic-webdav` needs
distinct WebDAV and Plex picks. Inspect the private run's `result.json`.

### Private broker contract

The private Python adapter (0600) provides a `sources(names)` context manager.
Yield lowercase names mapped to zero-argument callbacks returning one approved
account's JSON dictionary. Close sessions on exit. Or omit `--broker-adapter` and set
`PLOZZ_CINEMA_PREVIEW_BROKER` to a [private broker](live-checks.md#private-broker)
with a single random Base64URL path component of at least 22 characters.
Serve `GET /<source>` beneath it without redirects.

- Give each source one feature in `itemIDs`, optionally `previewItemIDs` and
  `fileSizes`. Share IDs are `f:` plus the exact relative path.
- Use the common server fields and optional `mediaSourceID`. Silo needs
  `accountID:profileID` and an encoded credential valid for over 360 seconds.
- Shares need `username` and `password` except NFS. Supply `host`, optional
  `port` and scoped `path` plus SMB `share`, NFS `exportPath` or SFTP
  `hostKeySHA256`. WebDAV, FTP and FTPS use a scoped `baseURL` instead.
  Encode the SFTP pin and optional `tlsLeafSHA256` as 32 bytes in Base64.

## PublicMetaDB tracking acceptance: independent preflight

Use real catalog titles, not generated media. In a private 0600 JSON file set
`schemaVersion: 1`. Give `publicMetaDB` its `ownedTestListID` and each entry in
`servers` (`plex`, `jellyfin`, `emby`) its `baseURL`, `serverID` and `userID`.
Each needs `tokenKeychainService` and `tokenKeychainAccount`. Plex can add a
`discoveryCredential` Keychain reference for the same user's cloud identity.

Allowlist 1–10 `titles`, covering each server. Give each a unique `caseID`,
`provider`, `itemID` and `content` with `tmdb_id` and `media_type` (`movie`
or `tv`). For TV use the series ID, add integer `season` and `episode` to
`content`, and set `seriesItemID` and `episodeOrder: "tmdb"` on the case
only after confirming the order.

Keep identities fixed. Choose new output paths in a private 0700 directory.

```sh
python3 tools/tracker-acceptance-preflight.py --config "$TRACKING" --output "$BEFORE"
# Perform the authorized action separately.
python3 tools/tracker-acceptance-preflight.py --config "$TRACKING" --output "$AFTER"
python3 tools/compare-tracker-baselines.py --before "$BEFORE" --after "$AFTER" --output "$COMPARISON"
```

Comparison exits 0 for unchanged state, 2 for changes and 1 for bad evidence.
Use `--require-unchanged server` for expected tracker changes. Equal reads
don't rule out intervening writes.

### Production app connection

Use the approved installed app in English on a booted simulator. Supply its
uppercase UDID and the expected lowercase executable hash from build evidence.

```sh
bash tools/run-tracker-connection-tests.sh --build-only "$PLATFORM"
bash tools/run-tracker-connection-tests.sh --run "$PLATFORM" "$SIM" "$APP_SHA256" negative
```

`negative` requires no saved key. TV also accepts `setup`, `persistence`
and `disconnect`. Runs allow five minutes, or 20 for TV `manual`.
For `browser` on TV, point
`PLOZZ_TRACKER_CONNECTION_HANDOFF` to a new private `browser-request.json`.
For TV `manual`, set `PLOZZ_TRACKER_MANUAL_INPUT_URL` to a one-shot private
loopback endpoint returning `{"key":"…"}`. For iOS `direct`, disable shared
clipboard and set `PLOZZ_TRACKER_TEST_LIST_NAME` and
`PLOZZ_TRACKER_MANUAL_INPUT_URL_FILE` (absolute 0600 file with only that URL).
Never use `typeText`: XCTest logs a prefix. Close the source and remove the
locator after the run.
