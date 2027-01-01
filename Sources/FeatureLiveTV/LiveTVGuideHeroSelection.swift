#if os(tvOS)
import FeatureLiveTVCore
import SwiftUI

@MainActor
@Observable
final class LiveTVGuideHeroSelection {
    var channelID: String? {
        didSet { if oldValue != channelID { channelChanged?(channelID) } }
    }
    var rowID: LiveTVGuideRowID?
    var program: LiveTVProgram?
    @ObservationIgnored var channelChanged: (@MainActor (String?) -> Void)?

    init(channelID: String? = nil, rowID: LiveTVGuideRowID? = nil) {
        self.channelID = channelID
        self.rowID = rowID
    }

    var untracked: (channelID: String?, rowID: LiveTVGuideRowID?, program: LiveTVProgram?) {
        (_channelID, _rowID, _program)
    }

    func setChannel(_ id: String?) {
        if channelID != id { channelID = id }
    }

    func setRow(_ row: LiveTVGuideRowID?) {
        if rowID != row { rowID = row }
    }

    func setProgram(_ program: LiveTVProgram?) {
        if self.program != program { self.program = program }
    }
}

struct LiveTVGuideHeroSlot<Content: View>: View {
    let selection: LiveTVGuideHeroSelection
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
    }
}
#endif
