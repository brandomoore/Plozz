# Navigation

Choose which pages and libraries appear in the app's navigation. Separately,
choose which tabs appear **inside** your libraries and in what order.

## Sub-features

- `navigation-switch` Switch destinations and go back within the current page.
- `navigation-style` Choose how to move around Apple TV with the remote.
- `navigation-shortcuts` Show, hide, rename or reorder pages and library shortcuts for your [profile](profiles.md).
- `navigation-preview` Preview the tab bar as you rearrange destinations on iPhone and iPad.
- `navigation-overflow` Reach destinations that don't fit on screen.
- `navigation-library-tabs` Reorder or hide Recommended, Browse, Collections, Playlists and Folders across your libraries.

## How to get to it (user POV)

### App navigation

- **Apple TV:** During [profile setup](profiles.md#set-up-a-profile),
  **Choose navigation for this profile** follows the theme picker.
  To change the style later or arrange shortcuts, open
  **Settings → Screens & Navigation → App navigation**.
  **Pinned Sidebar** (the default) keeps icons on the left while browsing.
  **Sidebar** opens the native sidebar from the top left. **Top Bar**
  scrolls horizontally. Highlight a destination and press Select to open it.
  If Settings is hidden from the Top Bar, use the gear in the profile picker.
  Under **Hide or Reorder Navigation**, press Select to pick up a row,
  move it up or down and press Select to drop it. Move it below **Hidden**
  to hide it, or hold Select for **Rename**.
- **iPhone and iPad:** Open **Settings → App navigation** from the Home
  profile menu. Drag a handle to reorder tabs and watch the preview update.
  Touch and hold a row to rename it. Use **Add tab** to search by destination,
  library or source and add several at once.
  On iPhone, drag a row across the **More** divider to change which tabs
  appear directly. A scrolling bar has no divider; swipe to reach more tabs.
  On iPad, the window layout determines whether you see tabs or a sidebar.
- **Mac:** Drag shortcuts in the sidebar, or press **Command-comma** and
  choose **App Navigation** to show, hide or rename them. Clear a custom
  name to restore the default.

Resetting app navigation restores shortcut order and visibility but
keeps custom names. Library tabs reset separately.

With [iCloud Sync](sync-and-recovery.md) on, each profile shares shortcut
order, visibility and names between devices of the same kind. iPhone and
iPad have separate layouts. Apple TVs also share the navigation style.
The Watchlist name stays the same on Home, in navigation and on its page
within each device family.

### Library tabs

- **Apple TV:** Open **Settings → Screens & Navigation → Libraries →
  Library Navigation**.
- **iPhone and iPad:** In **Settings → App navigation**, scroll to
  **Library tabs**. Drag or hide tabs and tap the preview to switch between them.

The arrangement applies to all libraries in this profile. Each library
shows only the tabs it supports. If none would be visible, **Browse**
stays available. The rows inside **Recommended** are
[set per library](libraries.md#customize-a-library), not by the tab order.

## Driving it with Plozz

Preconditions: Use a test profile with an enabled library, its shortcut
and a title you can find in [Search](search.md).

- **App navigation:** Move the library shortcut. On iPhone, drag it above
  **More** if available and compare the preview with the actual bar. Open
  the shortcut and check the library and server. Hide it and confirm the
  title is still available from that server in Search. Restore the shortcut
  and its order.
- **Library tabs:** Swap **Browse** and **Recommended** in the editor.
  If there's a preview, check it first. Open two libraries that support
  both tabs and check the new order. App shortcuts should stay put.
  Restore the original order.

The [iPhone check](../../.github/skills/plozz-verification/mobile.md) covers
dragging across **More**, adding multiple shortcuts and hiding and restoring
**Collections** in the library preview, not the resulting library pages.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/SettingsInteractionTests/testAppNavigationEntryAndTitleStayConsistent
```

For an Apple TV style change, use the [Settings remote checks](../../.github/skills/plozz-verification/tv.md#settings).
Back should return to the originating row. Leave Settings and reopen it:
the new style should now be visible.

## Gotchas

- Hiding a shortcut isn't parental control. Change library access to
  exclude content. An enabled library may need **Add tab** on mobile.
- On Top Bar, moving focus doesn't open a page. Down enters the open
  page, not the highlighted one.
- In a scrolled Settings list on Apple TV, Back can first bring the
  native Sidebar indicator back into view. Press Back again to open it.
- [Appearance](appearance.md) can change how tabs look and how overflow works.
