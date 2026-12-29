# Live TV

**Goal:** Search beyond the current guide category without losing your place.

**Route:** On iPhone, open Live TV (under More if needed). Choose a source with
guide listings, open a category and note the visible channels. Tap Search.

**Check:** Enter a term matching a channel in another category and a program.
Look for both within the selected source. Close search without selecting a
result: the original category and guide position should return. Search again
and select the channel to start its preview.

**iPhone fixture:** `LiveTVCategorySearchInteractionTests/testToolbarSearchSpansCategoriesAndRestoresThePreviousCategory`

**Watch for:** The search spans categories, not hidden channels or unauthorized
sources. A channel list alone doesn't prove program data is available. See
[guide and search behavior](../live-tv-prototype.md).
