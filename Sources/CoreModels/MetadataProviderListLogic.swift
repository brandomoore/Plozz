import Foundation

/// Resolves sparse household overrides against the build's known sources.
/// Providers above the divider are enabled in priority order; those below are disabled.
public enum MetadataProviderListLogic {
    public typealias Sections = OrderedVisibilityList.Sections<MetadataSource>
    public typealias ListItem = OrderedVisibilityList.ListItem<MetadataSource>

    public static func listItems(for sections: Sections) -> [ListItem] {
        OrderedVisibilityList.listItems(for: sections)
    }

    public static func moving(
        fromOffsets offsets: IndexSet,
        toOffset destination: Int,
        in sections: Sections
    ) -> Sections {
        OrderedVisibilityList.moving(fromOffsets: offsets, toOffset: destination, in: sections)
    }

    /// Keep each known provider exactly once, including sources added after the user
    /// saved a custom order. Explicitly disabled sources win conflicting entries.
    public static func sections(
        settings: MetadataProviderSettings,
        baselineOrder: [MetadataSource],
        baselineDisabled: Set<MetadataSource>
    ) -> Sections {
        let known = Set(baselineOrder)
        let userEnabled = settings.enabledOrder.map { MetadataSource(rawValue: $0) }.filter { known.contains($0) }
        let userDisabled = settings.disabledOrder.map { MetadataSource(rawValue: $0) }.filter { known.contains($0) }
        let userEnabledSet = Set(userEnabled)
        let userDisabledSet = Set(userDisabled)

        func isDisabled(_ source: MetadataSource) -> Bool {
            if userDisabledSet.contains(source) { return true }
            if userEnabledSet.contains(source) { return false }
            return baselineDisabled.contains(source)
        }

        var seen: Set<MetadataSource> = []
        var enabled: [MetadataSource] = []
        for source in userEnabled where !isDisabled(source) && seen.insert(source).inserted {
            enabled.append(source)
        }
        for source in baselineOrder where !isDisabled(source) && seen.insert(source).inserted {
            enabled.append(source)
        }
        var disabled: [MetadataSource] = []
        for source in userDisabled where isDisabled(source) && seen.insert(source).inserted {
            disabled.append(source)
        }
        for source in baselineOrder where isDisabled(source) && seen.insert(source).inserted {
            disabled.append(source)
        }
        return Sections(enabled: enabled, disabled: disabled)
    }

    public static func settings(
        _ settings: MetadataProviderSettings,
        selecting mode: MetadataProviderOrderMode,
        baselineOrder: [MetadataSource],
        baselineDisabled: Set<MetadataSource>
    ) -> MetadataProviderSettings {
        var updated = settings
        if mode == .custom, updated.enabledOrder.isEmpty, updated.disabledOrder.isEmpty {
            updated.setLists(
                enabled: baselineOrder.filter { !baselineDisabled.contains($0) },
                disabled: baselineOrder.filter(baselineDisabled.contains)
            )
        }
        updated.orderMode = mode
        return updated
    }

    public static func moved(_ source: MetadataSource, by delta: Int, in order: [MetadataSource]) -> [MetadataSource] {
        OrderedVisibilityList.moved(source, by: delta, in: order)
    }

    public static func disabling(_ source: MetadataSource, in sections: Sections) -> Sections {
        OrderedVisibilityList.disabling(source, in: sections)
    }

    public static func enabling(_ source: MetadataSource, in sections: Sections) -> Sections {
        OrderedVisibilityList.enabling(source, in: sections)
    }

    public static func stepped(_ source: MetadataSource, up: Bool, in sections: Sections) -> Sections {
        OrderedVisibilityList.stepped(source, up: up, in: sections)
    }
}
