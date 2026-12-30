import Foundation

public enum OrderedVisibilityList {
    public static func mergingOrder<Element: Hashable>(
        _ edited: [Element], into order: [Element], available: [Element]
    ) -> [Element] {
        let availableSet = Set(available)
        var iterator = edited.makeIterator()
        var result: [Element] = []
        for element in order {
            if availableSet.contains(element) {
                if let next = iterator.next() { result.append(next) }
            } else {
                result.append(element)
            }
        }
        while let next = iterator.next() { result.append(next) }
        var seen: Set<Element> = []
        return result.filter { seen.insert($0).inserted }
    }

    public enum Action: Equatable, Sendable {
        case hide, show, moveUp, moveDown, moveToTop, moveToBottom
    }

    public struct Edit<Element: Hashable>: Equatable {
        public let sections: Sections<Element>
        public let focusTarget: Element
    }

    public static func applying<Element: Hashable>(
        _ action: Action,
        to element: Element,
        in sections: Sections<Element>,
        keepingEnabled required: Set<Element> = []
    ) -> Edit<Element>? {
        var next = sections
        var focusTarget = element
        switch action {
        case .hide:
            guard !required.contains(element),
                  let index = next.enabled.firstIndex(of: element) else { return nil }
            next.enabled.remove(at: index)
            next.disabled.append(element)
            if !next.enabled.isEmpty {
                focusTarget = next.enabled[min(index, next.enabled.count - 1)]
            } else if let first = next.disabled.first {
                focusTarget = first
            }
        case .show:
            next = enabling(element, in: sections)
        case .moveUp, .moveDown:
            let delta = action == .moveUp ? -1 : 1
            if next.enabled.contains(element) {
                next.enabled = moved(element, by: delta, in: next.enabled)
            } else {
                next.disabled = moved(element, by: delta, in: next.disabled)
            }
        case .moveToTop, .moveToBottom:
            func moveToEdge(_ order: [Element]) -> [Element] {
                guard order.contains(element) else { return order }
                var result = order.filter { $0 != element }
                result.insert(element, at: action == .moveToTop ? 0 : result.count)
                return result
            }
            if next.enabled.contains(element) {
                next.enabled = moveToEdge(next.enabled)
            } else {
                next.disabled = moveToEdge(next.disabled)
            }
        }
        guard next != sections else { return nil }
        return Edit(sections: next, focusTarget: focusTarget)
    }

    public struct Sections<Element: Hashable>: Equatable {
        public var enabled: [Element]
        public var disabled: [Element]

        public init(enabled: [Element], disabled: [Element]) {
            self.enabled = enabled
            self.disabled = disabled
        }

        public var combined: [Element] { enabled + disabled }

        public func restoring(_ element: Element, at index: Int) -> Self? {
            guard let hidden = disabled.firstIndex(of: element), index >= 0 else { return nil }
            var updated = self
            updated.disabled.remove(at: hidden)
            updated.enabled.insert(element, at: min(index, enabled.count))
            return updated
        }
    }

    public enum ListItem<Element: Hashable>: Hashable {
        case element(Element)
        case divider
        case disabledPlaceholder

        public var element: Element? {
            guard case let .element(element) = self else { return nil }
            return element
        }
    }

    public static func listItems<Element: Hashable>(
        for sections: Sections<Element>
    ) -> [ListItem<Element>] {
        sections.enabled.map(ListItem.element)
            + [.divider]
            + (sections.disabled.isEmpty
                ? [.disabledPlaceholder]
                : sections.disabled.map(ListItem.element))
    }

    public static func moving<Element: Hashable>(
        fromOffsets offsets: IndexSet,
        toOffset destination: Int,
        in sections: Sections<Element>,
        keepingEnabled required: Set<Element> = []
    ) -> Sections<Element> {
        var items = listItems(for: sections)
        let movableOffsets = offsets
            .filter { items.indices.contains($0) && items[$0] != .divider && items[$0] != .disabledPlaceholder }
            .sorted()
        guard !movableOffsets.isEmpty else { return sections }

        let moving = movableOffsets.map { items[$0] }
        for index in movableOffsets.reversed() {
            items.remove(at: index)
        }
        let removedBeforeDestination = movableOffsets.filter { $0 < destination }.count
        let insertion = max(0, min(items.count, destination - removedBeforeDestination))
        items.insert(contentsOf: moving, at: insertion)

        guard let divider = items.firstIndex(of: .divider) else { return sections }
        let enabled = items[..<divider].compactMap(\.element)
        let disabled = items[items.index(after: divider)...].compactMap(\.element)
        guard !disabled.contains(where: required.contains) else { return sections }
        return Sections(enabled: enabled, disabled: disabled)
    }

    public static func moved<Element: Hashable>(
        _ element: Element,
        by delta: Int,
        in order: [Element]
    ) -> [Element] {
        var order = order
        guard let index = order.firstIndex(of: element) else { return order }
        let target = index + delta
        guard order.indices.contains(target) else { return order }
        order.swapAt(index, target)
        return order
    }

    public static func disabling<Element: Hashable>(
        _ element: Element,
        in sections: Sections<Element>
    ) -> Sections<Element> {
        guard sections.enabled.contains(element) else { return sections }
        var next = sections
        next.enabled.removeAll { $0 == element }
        next.disabled.insert(element, at: 0)
        return next
    }

    public static func enabling<Element: Hashable>(
        _ element: Element,
        in sections: Sections<Element>
    ) -> Sections<Element> {
        guard sections.disabled.contains(element) else { return sections }
        var next = sections
        next.disabled.removeAll { $0 == element }
        next.enabled.append(element)
        return next
    }

    public static func stepped<Element: Hashable>(
        _ element: Element,
        up: Bool,
        in sections: Sections<Element>,
        keepingEnabled required: Set<Element> = []
    ) -> Sections<Element> {
        var next = sections
        if let index = next.enabled.firstIndex(of: element) {
            if up {
                guard index > 0 else { return sections }          // already highest
                next.enabled.swapAt(index, index - 1)
            } else if index < next.enabled.count - 1 {
                next.enabled.swapAt(index, index + 1)
            } else {
                guard !required.contains(element) else { return sections }
                next.enabled.remove(at: index)
                next.disabled.insert(element, at: 0)
            }
            return next
        }
        if let index = next.disabled.firstIndex(of: element) {
            if !up {
                guard index < next.disabled.count - 1 else { return sections }  // already lowest
                next.disabled.swapAt(index, index + 1)
            } else if index > 0 {
                next.disabled.swapAt(index, index - 1)
            } else {
                next.disabled.remove(at: index)
                next.enabled.append(element)
            }
            return next
        }
        return sections
    }

    public static func resolving<Element: Hashable>(
        available: [Element],
        order: [Element],
        hidden: Set<Element>
    ) -> Sections<Element> {
        let availableSet = Set(available)
        var seen: Set<Element> = []
        var ordered: [Element] = []
        for element in order where availableSet.contains(element) && seen.insert(element).inserted {
            ordered.append(element)
        }
        for element in available where seen.insert(element).inserted {
            ordered.append(element)
        }
        return Sections(
            enabled: ordered.filter { !hidden.contains($0) },
            disabled: ordered.filter { hidden.contains($0) }
        )
    }
}
