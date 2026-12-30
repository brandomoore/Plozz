# Presentation and Showcase

## Cards and hero text

Showcase changes the default caption treatment within Home or Recommended.
It is not a separate preference. Clear that context when entering another
destination and forward it when hosting a row in UIKit.

On mobile, reserve the subtitle line on labeled poster and series-artwork
rails even when a card has no subtitle. Otherwise adjacent captions and
loading placeholders disagree about row height.

Size native TV poster slots from the artwork and caption, rounding artwork
height up. TVUIKit's focus margins settle after layout. Including them in
row measurements moves the pinned row as new cards appear.

Resolve localized playback labels in UIKit with the current app locale.
Keep episode numbers separate so a retained button can change language.

For an episode on Home, use a synopsis only if the parent series ID and
account match. Leave it blank rather than exposing episode spoilers.
Keep the original episode for playback and watch state.

## Showcase

In [Hero + Showcase](../features/home.md#choose-how-home-looks-on-apple-tv),
the featured hero, Showcase preview and rows have separate hosts. Keep
them mounted across handoffs. Forward [public presentation values](../../Sources/CoreUI/README.md#tvos-hosting-and-focus),
not the entire SwiftUI environment. Copying another hosting tree's private
accessibility state can hide its controls from VoiceOver.

### Focus and remote input

While the hero is active, the visible portion of the rows must not take
focus. Down needs a usable card or enabled control. A loading row above
the focused shelf must not steal its position when it fills. Track the
shelf by ID, not index.

Release the first-entry restriction as soon as UIKit commits focus to
a row. Waiting for the animation or a SwiftUI update loses a second Down.
Include SwiftUI focus items as well as native views.

Hidden destinations may produce no geometric focus proposal. Handle both
arrow presses and indirect swipes at the hero boundary. Let native panning
and the swipe recognizer coexist. After a swipe crosses the boundary,
reject further movement in that direction from the same gesture, including
momentum after lift. Reset on new contact or a button press, not a timer.

For short rows, attach focus guides to the UIKit row container. Cover only
the empty gutters and target the nearest visible edge card. A row-wide
guide can pull focus to the first or remembered card instead of preserving
the viewer's column.

Keep the button that received a held Left or Right press mounted until
release, even if the visible card window moves past it. Removing it stops
tvOS repeats. Keep the full row tree for VoiceOver. Route Play/Pause to the
focused card, not the preview, which can lag behind on older TVs.

### Scrolling and animation

Showcase owns vertical scrolling. Disable automatic focus scrolling only
on the outer viewport. Keep horizontal scrolling native. Extend the
viewport itself into the gutter: disabling clipping on a hosted child
doesn't stop SwiftUI from hiding cards outside the viewport.

Keep vertical row hosts in a `VStack`. The model offset reaches its target
before the viewer sees the move. A lazy stack can recycle rows still on
screen. When deferring distant shelves, preserve intervening slot heights.

Let Core Animation start movement at transaction commit. A timestamp
captured before layout can spend the animation before its first frame.
Add each new displacement to the running springs rather than restarting
them on every press. Use elapsed layer time to detect completion: a
finished animation can still be registered.

Drive the mask and details column from the moving viewport's position
between measured row heights. A separate animation toward the final height
can uncover a taller intervening row during rapid reversals. Reduce Motion
uses the same stops without travel.

With the native sidebar, include the hidden hero's distance in both the
scroll offset and top padding. This hides the Home control on the first
Down without moving the cards. Treat that change as a new coordinate
origin, not another scroll step. Returning to the top must reset both the
row position and the hero stage.
