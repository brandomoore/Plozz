import CoreModels
import SwiftUI

public extension HomeRowChoice {
    var displayName: Text {
        localizedTitle.map(Text.init) ?? Text(verbatim: title)
    }
}

public extension HomeRow {
    var displayName: Text {
        customTitle.map { Text(verbatim: $0) } ?? Text(title)
    }
}
