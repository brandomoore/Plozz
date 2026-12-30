# Apple build leases and maintenance windows

## Protect a build

Hold one shared lease from the first write through generation, resolution,
signing, upload, processing, distribution and tagging. Protect queued gaps
too. Separate wrappers around each command leave cleanup free to start
between them. Set `LANE` to the absolute path of the whole workflow; the
wrapper changes to the repository root.

```sh
tools/with-apple-build-lease.sh plozz/whole-lane -- "${LANE:?}"
/usr/bin/python3 tools/lib/apple_build_lease.py inspect
```

Nested processes need the authenticated file descriptors, not just environment
variables. Follow [run-bounded.py](../tools/run-bounded.py) for `pass_fds`.
Don't inherit unrelated descriptors or start a new lease after validation fails.

Shared leases can overlap. Exclusive cleanup refuses outstanding records.
A completed writer's record can remain until all shared descriptors close.
For a failed lane, preserve the record ID and evidence for owner review.
Neither a dead PID nor an empty process list releases it.

## Review a window

The companion policy binds owner attestations and human approval to an exact
manifest. It doesn't authorize deletion by the [disk scripts](disk-reclaim.md).
Keep suspension in place and broad schedules disabled.

```sh
policy=tools/apple-maintenance-policy.py
"$policy" protocol
"$policy" host
"$policy" worktree-snapshot "$ROOT"
"$policy" validate --request "$REQUEST" --manifest "$MANIFEST"
```

Use the existing interlock namespace and absolute physical paths. Keep
requests, manifests and evidence private to the effective user (0600).
See [the validator](../tools/lib/apple_maintenance_policy.py) for exact fields.

1. Inventory every current and legacy root for Plozz, Mozz, Strozz (`twozz`)
   and Hozz. Include unregistered clones, manual writers and all cleanup
   entrypoints. A Git snapshot can't discover them all. Renew review if a
   worktree, branch, HEAD or writer changes.
2. Obtain evidence from each owner. Only writers matching the `protocol`
   bundle and holding full-lane shared leases may have active or queued work.
   Disable or explicitly hold other writers for the whole window. Disable
   every cleanup path that doesn't enforce the companion.
3. Get human approval after the attestations, within the same open UTC window
   of at most two hours. Verify identities and authority independently. File
   digests bind the documents but don't authenticate their authors.

## Install only with explicit approval

Set `EXPECTED` to `absent` for first installation or the current companion's
raw SHA-256 for replacement. Inspect the file after an error before retrying.

```sh
"$policy" install --request "$REQUEST" --manifest "$MANIFEST" --expect-current "$EXPECTED"
```

Installation takes `policy.lock` exclusively. It doesn't change `SUSPENDED`,
`rollout-policy-v1` or lease records. Any separately authorized gate change
requires the same exclusive policy lock.

Only a cleanup adapter holding the inherited exclusive lease can run:

```sh
"$policy" check --manifest "$MANIFEST" --window-id "$WINDOW_ID"
```

Exit 75 is refusal. Even a successful check only binds the approved manifest.
The adapter must verify each released build output's identity, content, age
(whole tree at least 72 hours), open files and retention requirements. Recheck
the window before each unlink. On expiry or cancellation, stop and preserve
the journal and partial output for review.
