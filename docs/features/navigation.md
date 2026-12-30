# Navigation

Get to the pages and libraries you use most, put them in the order you
want and return to what you were doing.

## Sub-features

- `navigation-switch` Switch destinations and go back within the current page.
- `navigation-style` Choose how to move around Apple TV with the remote.
- `navigation-shortcuts` Show, hide, rename or reorder pages and library shortcuts for your [profile](profiles.md).
- `navigation-overflow` Reach destinations that don't fit on screen.

## How to get to it (user POV)

- **Apple TV:** Open **Settings → Screens & Navigation → App navigation**.
  **Pinned Sidebar** (the default) keeps icons on the left while browsing.
  **Sidebar** opens the native sidebar from the top left. **Top Bar**
  scrolls horizontally. Highlight a destination and press Select to open it.
  If Settings is hidden from the Top Bar, use the gear in the profile picker.
- **iPhone:** Use the tabs, including **More** for extra destinations.
  If you see a scrolling bar instead, swipe along it. Open **Settings**
  from the Home profile menu, then **App navigation → Add tab** to restore
  a hidden shortcut.
- **iPad:** Use the tabs or sidebar depending on window size and layout.
  The same **App navigation** editor controls which destinations appear.
- **Mac:** Drag shortcuts in the sidebar, or press **Command-comma** and
  choose **App Navigation** to show or hide them.

## Driving it with Plozz

Preconditions: Use a test profile with an enabled library, its shortcut
and a title you can find in [Search](search.md).

Move the shortcut, open it and check the library and server. Hide just the
shortcut. It should disappear from navigation, but the title should still
be available from that server in Search. Restore the shortcut and its order.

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
