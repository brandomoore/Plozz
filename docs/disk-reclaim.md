# Preview Apple build cache cleanup

Keep `--dry-run`. Both scripts default to deletion. Neither checks an
[attested maintenance window](apple-maintenance-windows.md) or limits itself
to an owner-released manifest. Keep broad schedules disabled.

```sh
tools/prune-deriveddata.sh --dry-run --this
tools/prune-deriveddata.sh --dry-run --worktree "$ROOT"
tools/prune-deriveddata.sh --dry-run --stale-days 7
tools/reclaim-disk.sh --dry-run --days 7 --no-extras
```

`--stale-days` adds idle worktrees to orphaned DerivedData. `--no-extras`
skips Homebrew, DeviceSupport and simulator cleanup. It **doesn't** exclude
the shared module cache or Git worktree pruning. A preview isn't a list of
safe deletions.

## Why cleanup refused

```sh
/usr/bin/python3 tools/lib/apple_build_lease.py inspect
/usr/bin/python3 tools/lib/apple_build_lease.py required-rollout
```

The lease uses the effective user's physical home, not an overridden `HOME`.
Under `~/.config/smart-disk-maintenance`, `SUSPENDED` blocks cleanup.
The exclusive lease also requires an exact `apple-build-interlock-v1/rollout-policy-v1`
and no outstanding records. Don't remove the marker, create the policy or clear
records to unblock a run. The legacy policy can't express Hozz or expiry.

Process checks normally require 120 quiet seconds within 900 seconds. Recent
modifications and open files can still block a path. Silence doesn't prove
that an owner has released a build.

Preserve source, Git state, release evidence, archives, dSYMs, SDKs, simulators
and shared caches. Share SwiftPM's compressed cache, not writable checkouts or
extracted artifacts. Keep each writer's package workspace separate.
