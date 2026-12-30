// Adapted from brandomoore/Mozz at 58dab0015d09a4978f2c484e072d1bc0e30f69dc.
// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
// See Mozz-NOTICE.txt. Plozz adapters retain the original player motion and geometry.
#if os(iOS)
import SwiftUI

// MARK: - Adaptive layout rules
//
// Where navigation, the dock and the player sit at a given width — as rules,
// not as `if wide` scattered through the views.
//
// The twin of Android's `PlayerLayout.kt`, and deliberately the same shape:
// arithmetic and enums, no view code, so what travels between the clients is the
// *reasoning* — which panel shows where, what the dock morphs from — rather than
// a screenful of one platform's UI framework. Anything a second client would
// have to guess at belongs here with a comment saying why.
//
// See ADR-0016.

/// How the expanded player arranges itself.
///
/// Note there is exactly one piece of *state* behind this — `PlayerPanel?` — and
/// width only decides how that state is drawn. That is the whole design: closing
/// the queue means the same thing on a phone and an iPad, so rotating (or, on a
/// folding phone, unfolding) mid-song rearranges the screen without ever
/// changing what you asked for.
enum PlayerPresentation: Equatable {
    /// No panel: artwork centred, given the whole width.
    case artwork

    /// Player on the left, queue or lyrics in a column of their own on the right.
    case panelBeside

    /// The panel takes the artwork's place, leaving the transport where it was.
    /// The only honest option when there is one column.
    case panelInstead
}

/// The rule. Two inputs, three outcomes, no hidden state.
func playerPresentation(wide: Bool, panel: PlayerPanel?) -> PlayerPresentation {
    guard panel != nil else { return .artwork }
    return wide ? .panelBeside : .panelInstead
}
#endif
