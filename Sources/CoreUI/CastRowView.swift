#if canImport(SwiftUI)
import SwiftUI
import CoreModels

/// A horizontally-scrolling, focusable row of cast/crew members, each shown as a
/// circular headshot with their name and (for actors) the character they play.
/// For anime this surfaces the voice cast — exactly the metadata the web client
/// shows but that Plozz previously dropped.
public struct CastRowView: View {
    /// `nil` hides the header entirely (previously spelled as an empty string,
    /// which a LocalizedStringResource can't express).
    private let title: LocalizedStringResource?
    private let credits: [MediaPersonCredit]
    /// Leading inset for the title and first headshot. Detail pages pass the
    /// hero leading padding so the cast row aligns with the hero text above.
    private let leadingInset: CGFloat
    private let topFocusClearance: CGFloat
    private let onFocusEntered: (() -> Void)?

    @Environment(\.plozzMetrics) private var metrics
    #if os(tvOS)
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.firstCardFocusRequest) private var firstCardFocusRequest
    @State private var castHasFocus = false
    @State private var lastFocusedCreditID: String?

    private var entryCreditID: String? {
        guard !castHasFocus, !voiceOver else { return nil }
        if let lastFocusedCreditID, credits.contains(where: { $0.id == lastFocusedCreditID }) {
            return lastFocusedCreditID
        }
        return credits.first?.id
    }
    #endif

    public init(
        title: LocalizedStringResource? = "Cast",
        people: [MediaPerson],
        leadingInset: CGFloat = PlozzTheme.Metrics.screenPadding,
        topFocusClearance: CGFloat = 0,
        onFocusEntered: (() -> Void)? = nil
    ) {
        self.init(title: title, credits: MediaPersonCredit.ordered(people), leadingInset: leadingInset,
                  topFocusClearance: topFocusClearance, onFocusEntered: onFocusEntered)
    }

    package init(
        title: LocalizedStringResource?, credits: [MediaPersonCredit], leadingInset: CGFloat,
        topFocusClearance: CGFloat, onFocusEntered: (() -> Void)?
    ) {
        self.title = title
        self.credits = credits
        self.leadingInset = leadingInset
        self.topFocusClearance = topFocusClearance
        self.onFocusEntered = onFocusEntered
    }

    public var body: some View {
        if !credits.isEmpty {
            let trailingInset = max(PlozzTheme.Metrics.screenPadding, metrics.circleFocusPadding)
            #if os(tvOS)
            let entryID = entryCreditID
            #endif
            VStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
                if let title {
                    Text(title)
                        .font(.system(size: metrics.sectionHeaderFontSize, weight: .bold))
                        .padding(.leading, leadingInset)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: metrics.cardSpacing) {
                        ForEach(credits) { credit in
                            CastMemberCard(credit: credit) {
                                #if os(tvOS)
                                lastFocusedCreditID = credit.id
                                #endif
                                onFocusEntered?()
                            }
                            #if os(tvOS)
                            .disabled(entryID != nil && entryID != credit.id)
                            .environment(\.firstCardFocusRequest, credit.id == credits.first?.id ? firstCardFocusRequest : nil)
                            #endif
                        }
                    }
                    .scrollTargetLayout()
                    #if os(tvOS)
                    // A lazy focus target can be outside the viewport until tvOS
                    // scrolls it into view. Only leaving the content should gate entry.
                    .background {
                        NativeFocusRegionObserver(
                            onFocusExited: { castHasFocus = false },
                            onFocusEntered: { castHasFocus = true }
                        )
                    }
                    #endif
                    // Keep the rail clipping (no `scrollClipDisabled`) so the focus
                    // engine holds the first/last card at its inset, and reserve room
                    // *inside* the clip for the focused card's lift + shadow. The
                    // negative outer padding restores the original 12/24 insets, so
                    // the row's height is unchanged — only the clip grows.
                    .padding(.vertical, metrics.railShadowClearance)
                    .padding(.top, topFocusClearance)
                }
                .contentMargins(.leading, leadingInset, for: .scrollContent)
                .contentMargins(.trailing, trailingInset, for: .scrollContent)
                #if os(tvOS)
                .ignoresSafeArea(.container, edges: .trailing)
                #endif
                .fittingSpecialtyMediaRail(leadingInset: leadingInset, spacing: metrics.cardSpacing,
                                           horizontalContentMargins: leadingInset + trailingInset)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                .accessibilityIdentifier("detail-cast-rail")
                .padding(.top, metrics.railClearanceOffset(for: PlozzTheme.Spacing.small) - topFocusClearance)
                .padding(.bottom, metrics.railClearanceOffset(for: PlozzTheme.Spacing.large))
            }
        }
    }
}

/// A single cast member: a circular avatar that lifts on focus with the shared
/// circular glass halo, and the person's name and role beneath. A deliberately
/// smaller, density-aware variant of the artist/profile circular style.
private struct CastMemberCard: View {
    let credit: MediaPersonCredit
    let onFocusEntered: (() -> Void)?
    private var person: MediaPerson { credit.person }

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.specialtyMediaRailViewport) private var viewport
    @Environment(\.locale) private var locale
    /// Installed per navigation stack. When absent the tile stays inert, which is
    /// the right behaviour on surfaces that have nowhere to push a person to.
    @Environment(\.mediaPersonNavigator) private var navigateToPerson

    /// Cast cards read a touch small on the detail page, so scale the whole tile
    /// (avatar + caption type) up 25%. `CastRowView` is detail-page-only, so this
    /// doesn't affect any other surface.
    private static let scale: CGFloat = 1.25

    var body: some View {
        let margin = metrics.circleFocusPadding
        let slot = viewport.slot(preferred: metrics.castTileDiameter * Self.scale + 2 * margin, sideMargin: margin)
        let diameter = max(1, slot - 2 * margin)
        CircularFocusTile(
            diameter: diameter,
            focusPadding: metrics.circleFocusPadding,
            action: { navigateToPerson?(person) },
            onFocusChange: { focused in
                if focused { onFocusEntered?() }
            },
            nativeName: person.name,
            avatar: { avatar },
            caption: { _ in
                VStack(spacing: 2) {
                    Text(person.name)
                        .accessibilityIdentifier("cast-name-\(person.id)")
                        .font(.system(size: 22 * Self.scale, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let role = credit.caption(locale: locale) {
                        Text(role)
                            .font(.system(size: 19 * Self.scale))
                            .plozzForeground(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: slot)
                .multilineTextAlignment(.center)
            }
        )
        .plozzCircularFocusStyle()
    }

    @ViewBuilder
    private var avatar: some View {
        if let imageURL = person.imageURL {
            FallbackAsyncImage(urls: [imageURL], variant: .personHeadshot) { placeholder }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.12))
            Text(initials)
                .font(.system(size: 48 * Self.scale, weight: .semibold))
                .plozzForeground(.secondary)
        }
    }

    private var initials: String {
        let parts = person.name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first }.map(String.init)
        return letters.joined().uppercased()
    }
}

#endif
