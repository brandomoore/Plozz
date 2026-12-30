// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI

// MARK: - Adaptive layout rules

enum PlayerPresentation: Equatable {
    case artwork

    case panelBeside

    case panelInstead
}

func playerPresentation(wide: Bool, panel: PlayerPanel?) -> PlayerPresentation {
    guard panel != nil else { return .artwork }
    return wide ? .panelBeside : .panelInstead
}
#endif
