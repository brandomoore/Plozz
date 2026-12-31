#if canImport(SwiftUI)
import CoreModels
import Foundation

enum SonosRowID: Hashable {
    case header
    case start, end
    case setting(SonosSetting)
    case add
    case showVolume, format, restore, find, removeRoom
}

struct SonosTableLayout: Equatable {
    struct Section: Equatable {
        enum Label: Equatable { case schedule, settings }
        var label: Label?
        var columns: [[SonosRowID]]
    }

    var sections: [Section]

    var isTwoColumn: Bool { sections.contains { $0.columns.count > 1 } }
    var rows: [SonosRowID] { sections.flatMap { $0.columns.flatMap { $0 } } }

    static let singleColumnLimit = 7

    static func make(isNight: Bool, settings: [SonosSetting], canAdd: Bool) -> SonosTableLayout {
        let tail: [SonosRowID] = settings.map { .setting($0) } + (canAdd ? [.add] : [])
        guard isNight else {
            let all = tail
            guard !all.isEmpty else { return SonosTableLayout(sections: []) }
            return SonosTableLayout(sections: [
                Section(label: nil, columns: all.count <= singleColumnLimit ? [all] : split(all)),
            ])
        }
        let wide = tail.count > 4
        return SonosTableLayout(sections: [
            Section(label: .schedule, columns: wide ? [[.start], [.end]] : [[.start, .end]]),
            Section(label: .settings, columns: wide ? split(tail) : [tail]),
        ])
    }

    static func split(_ ids: [SonosRowID]) -> [[SonosRowID]] {
        let half = (ids.count + 1) / 2
        return [Array(ids.prefix(half)), Array(ids.dropFirst(half))]
    }
}

struct SonosAddColumns: Equatable {
    struct Group: Equatable {
        var group: SonosSettingInfo.Group
        var settings: [SonosSetting]
    }

    var left: [SonosSetting]
    var right: [Group]

    static func make(offered: [SonosSetting]) -> SonosAddColumns {
        let set = Set(offered)
        func members(_ group: SonosSettingInfo.Group) -> [SonosSetting] {
            SonosSettingInfo.order.filter { set.contains($0) && SonosSettingInfo.info(for: $0).group == group }
        }
        return SonosAddColumns(
            left: members(.speaker),
            right: [SonosSettingInfo.Group.sub, .surrounds, .volume]
                .map { Group(group: $0, settings: members($0)) }
                .filter { !$0.settings.isEmpty })
    }

    var isEmpty: Bool { left.isEmpty && right.isEmpty }
    var ordered: [SonosSetting] { left + right.flatMap(\.settings) }
}
#endif
