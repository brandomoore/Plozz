# State management

Views own temporary presentation state. Give cross-screen decisions to a
named coordinator in `Feature*Core` or a process service in `AppRuntime`.
Share the policy and typed events. Leave platform APIs and availability
checks in adapters.

## Ownership and cancellation

- Use `@MainActor @Observable` for new UI models. Keep background work in
  services or actors and framework-required Combine bridges in adapters.
  Own shared state at the root with `@State`, inject it through `@Environment`
  and use `@Bindable` for bindings.
- `tools/arch-guard.py` limits tracked mutable properties. Use
  `@ObservationIgnored` only when changes need not trigger rendering.
- Prefer structured concurrency. Keep GCD for API requirements or measured
  ordering constraints. Cancel superseded tasks and stop page-local work
  on disappearance. Respect cancellation in `Task.sleep(for:)`.
- After suspension, recheck profile, account, server user, source and
  authorization before publishing or writing. A generation alone isn't
  enough. Replace profile-scoped models and invalidate outstanding requests
  when the active profile changes.
- Keep deleted profiles tombstoned in `MediaAliasLedgerModel` until both
  the alias file and legacy Keychain records are gone. Startup sync, deletion
  and restoration must await the same per-profile purge off the main thread.
  Retry a failed purge before exposing aliases. A concurrent deletion wins
  over an older restore.

## Foreground and return

Use `ContentRefreshCoordinator` for [Home and detail refresh](feature-home/refresh-and-watch-state.md).
Don't add a second foreground listener. SwiftUI can coalesce `scenePhase`
changes across suspension. `ContentRefreshLifecycleReader` uses UIKit
notifications to catch that return.

Register each mounted page separately with `.contentRefreshSurface`, even
for two pushes of the same title. Give it stable content identity and
visibility. Only the top visible page receives work. Re-register retained
pages on reset. Keep timing and actions in `ContentRefreshProfile`.

Make repeated callbacks harmless. Exercise each platform policy with the
same synthetic transitions and an injected monotonic clock. Use hosted
checks for lifecycle delivery and SwiftUI task cancellation.

## Keeping Home visible

Keep one mobile Home model per profile and source scope. A newly available
catalog changes the reader, not the page identity. Hiding a view cancels
its request, not the model's shared load.

Restore authorized rows before the network answers. Refresh visible content
silently. Reserve only unresolved rows, not a second page. Don't prune
a snapshot just because the account store hasn't finished loading.
Keep the current hero lineup through provisional results and match the
visible slide by title identity rather than provider ID.

An old snapshot isn't proof of the current viewer's history. Don't replace
Continue Watching with an empty row just because another row succeeded.
Distinguish confirmed absence from a failed or incomplete read, both on
screen and when saving. See [page loading](page-loading-scaffold.md).
