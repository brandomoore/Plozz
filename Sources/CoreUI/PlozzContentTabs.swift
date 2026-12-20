#if os(iOS)
import SharedRendering
import SwiftUI

public extension PlozzContentTabs where Style == PlozzSeasonTabStyle, ContextActions == EmptyView {
    init(
        options: [Option], id: KeyPath<Option, ID>, selection: ID?, horizontalInset: CGFloat,
        title: @escaping (Option) -> Text, tabIdentifier: @escaping (Option) -> String,
        onSelect: @escaping (Option) -> Void
    ) {
        self.init(options: options, id: id, selection: selection, horizontalInset: horizontalInset,
                  title: title, tabIdentifier: tabIdentifier, tabStyle: PlozzSeasonTabStyle.init(isSelected:),
                  contextActions: { _ in EmptyView() }, onSelect: onSelect)
    }
}
#endif
