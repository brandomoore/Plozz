#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import CoreUI
import CoreModels
import MetadataKit

struct CastPanelView: View {
    static func creditArtworkSource(
        for item: MediaItem, policy: ArtworkPresentationPolicy
    ) -> MediaArtworkSource {
        MediaArtworkSource(
            item: item, placement: item.kind == .episode ? .seriesPoster : .poster,
            policy: policy.forArea(.playback)
        )
    }

    static func creditArtworkLookup(for item: MediaItem, router: ArtworkRouter = .shared) async -> URL? {
        await ArtworkSession.artworkResolveLimiter.run {
            guard !Task.isCancelled else { return nil }
            return await router.artworkURL(
                for: item, placements: [item.kind == .episode ? .seriesPoster : .poster]
            )
        }
    }

    @Environment(\.playerCardMetrics) private var metrics
    let model: PlayerControlsModel
    @FocusState.Binding var focus: PlayerControls.FocusSlot?
    @Binding var detailPerson: MediaPerson?

    /// Clearing detailPerson directly bypasses focus restoration and can leave all but one face
    /// disabled. The close request must survive view recreation.
    @Binding var closeRequest: Int
    let isCardOpen: Bool
    let revealClock: Animation

    private static let maximumFaces = 20

    @State private var lastOpenedIndex = 0
    @State private var isExpanded = false
    @State private var restoringToIndex: Int?
    @State private var cardFrames: [String: CGRect] = [:]
    @State private var photoFrames: [String: CGRect] = [:]
    @State private var panelSize: CGSize = .zero

    private func faceWidth(in width: CGFloat) -> CGFloat {
        MediaRailViewport(width: width, spacing: metrics.columnSpacing)
            .slot(preferred: metrics.castCardWidth, sideMargin: metrics.castHeadshotSideSpace, rounding: .up)
    }

    static let drillDuration: TimeInterval = 0.38
    static let drill: Animation = .smooth(duration: drillDuration)
    static let drillTeardown: Duration = .milliseconds(Int(drillDuration * 1000) + 30)

    private static func faceID(_ person: MediaPerson) -> String { "cast.face.\(person.id)" }

    private var people: [MediaPerson] {
        Array(model.infoCard.cast.prefix(Self.maximumFaces))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            castCollection
                .opacity(isExpanded ? 0 : 1)
                // Disabling the focused scroll view makes tvOS shift it toward the
                // leading edge. Disable individual faces to preserve the offset.
                .accessibilityHidden(detailPerson != nil)
                .animation(.easeOut(duration: 0.28), value: isExpanded)

            if let person = detailPerson {
                CastMemberDetail(
                    person: person,
                    loader: model.infoCard.castDetailLoader,
                    onOpenPage: model.infoCard.openPersonPage,
                    onOpenTitle: model.infoCard.openTitlePage,
                    focus: $focus,
                    contentVisible: isExpanded,
                    isExpanded: isExpanded,
                    collapsedHeadshot: collapsedHeadshotFrame,
                    onBack: closeDetail
                )
                .mask(alignment: .topLeading) {
                    if metrics.isVertical {
                        Rectangle()
                    } else {
                        revealMask
                    }
                }
            }
        }
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(CastCardFrameKey.self) { cardFrames = $0 }
        .onPreferenceChange(CastPhotoFrameKey.self) { photoFrames = $0 }
        .modifier(PlayerCardHeight(metrics: metrics))
        .frame(height: metrics.isVertical ? verticalPanelHeight : nil, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Measure after applying the frames or a short cast limits the detail mask to the
        // row's intrinsic width instead of the full card.
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { panelSize = geometry.size }
                    .onChange(of: geometry.size) { _, size in panelSize = size }
            }
        }
        .onChange(of: closeRequest) { _, _ in
            guard detailPerson != nil else { return }
            closeDetail()
        }
    }

    static let space = "cast.panel"

    private var verticalPanelHeight: CGFloat {
        let rows = CGFloat(people.count)
        let natural = rows * metrics.castRowHeight + max(rows - 1, 0) * 8
        return min(max(natural, 260), metrics.cardHeight)
    }

    private func isFaceDisabled(_ index: Int) -> Bool {
        if detailPerson != nil { return true }
        if let restoringToIndex { return index != restoringToIndex }
        return false
    }

    private func isDrillSource(_ person: MediaPerson) -> Bool {
        detailPerson?.id == person.id
    }

    private var openedCardFrame: CGRect? {
        guard let person = detailPerson else { return nil }
        return cardFrames[person.id]
    }

    private var originOfOpenedCard: CGPoint {
        openedCardFrame?.origin ?? .zero
    }

    private var collapsedHeadshotFrame: CGRect? {
        guard let person = detailPerson else { return nil }
        guard let measured = photoFrames[person.id] else {
            return openedCardFrame.map {
                CGRect(
                    x: $0.minX + metrics.castHeadshotOrigin.x,
                    y: $0.minY + metrics.castHeadshotOrigin.y,
                    width: metrics.castHeadshot,
                    height: metrics.castHeadshot
                )
            }
        }
        // Focus scale unwinds as the card loses focus during the drill. Applying it to the
        // measured frame moves the animation target mid-flight.
        return measured
    }

    private var revealMask: some View {
        let collapsed = openedCardFrame ?? CGRect(
            x: 0, y: 0,
            width: faceWidth(in: panelSize.width),
            height: metrics.cardHeight
        )
        let radius = isExpanded
            ? metrics.panelCornerRadius
            : metrics.panelCornerRadius
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .frame(
                width: isExpanded ? panelSize.width : collapsed.width,
                height: isExpanded ? panelSize.height : collapsed.height
            )
            .offset(
                x: isExpanded ? 0 : collapsed.minX,
                y: isExpanded ? 0 : collapsed.minY
            )
    }

    private func openDetail(_ person: MediaPerson, at index: Int) {
        lastOpenedIndex = index
        detailPerson = person
        isExpanded = false
        Task { @MainActor in
            await Task.yield()
            withAnimation(Self.drill) { isExpanded = true }
            claimFocus(.castBack)
        }
    }

    private func closeDetail() {
        withAnimation(Self.drill) { isExpanded = false }
        Task { @MainActor in
            try? await Task.sleep(for: Self.drillTeardown)
            // Up can close the detail after focus reaches the tab. Restoring a face
            // then pulls focus back down and blocks navigation to the scrub bar.
            let shouldRestoreFocus = Self.isInsideDetail(focus)
            if shouldRestoreFocus {
                restoringToIndex = lastOpenedIndex
            }
            detailPerson = nil
            if shouldRestoreFocus {
                claimFocus(.castMember(lastOpenedIndex))
            }
        }
    }

    private static func isInsideDetail(_ slot: PlayerControls.FocusSlot?) -> Bool {
        switch slot {
        case .castBack, .castMore, .castCredit: return true
        default: return false
        }
    }

    private func claimFocus(_ target: PlayerControls.FocusSlot) {
        Task { @MainActor in
            // tvOS publishes focus changes asynchronously. Checking immediately can
            // trigger a second scroll into view even when the first write succeeds.
            focus = target
            try? await Task.sleep(for: .milliseconds(120))
            let tookFirstTime = focus == target
            if !tookFirstTime { focus = target }
            restoringToIndex = nil
        }
    }

    @ViewBuilder
    private var castCollection: some View {
        if metrics.isVertical {
            castList
        } else {
            #if os(tvOS)
            GeometryReader { geometry in
                faceRow(faceWidth: faceWidth(in: geometry.size.width))
            }
            .frame(height: metrics.cardHeight)
            #else
            faceRow(faceWidth: faceWidth(in: panelSize.width))
            #endif
        }
    }

    private var castList: some View {
        FadingScrollView(
            maxHeight: metrics.cardHeight,
            fadeLength: metrics.contentPadding * 2,
            verticalContentInset: 0
        ) {
            LazyVStack(spacing: 8) {
                ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                    Button { openDetail(person, at: index) } label: {
                        CastListRow(person: person)
                    }
                    .buttonStyle(PlayerOverVideoCardStyle(
                        focused: false,
                        cornerRadius: metrics.panelCornerRadius - 6,
                        focusScale: 1,
                        pressScale: 0.98,
                        mediaGlass: true
                    ))
                    .disabled(isFaceDisabled(index))
                    .focused($focus, equals: .castMember(index))
                    .accessibilityIdentifier("player-cast-face-\(person.id)")
                    .id(Self.faceID(person))
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: CastCardFrameKey.self,
                                value: [person.id: geometry.frame(in: .named(CastPanelView.space))]
                            )
                        }
                    }
                }
            }
        }
    }

    private func faceRow(faceWidth: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: metrics.columnSpacing) {
                ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                    Button { openDetail(person, at: index) } label: {
                        CastFaceCard(person: person, width: faceWidth)
                    }
                    .buttonStyle(PlayerOverVideoCardStyle(
                        cornerRadius: metrics.panelCornerRadius,
                        focusScale: CastFaceCard.focusScale,
                        pressScale: 1,
                        mediaGlass: true
                    ))
                    .frame(width: faceWidth, height: metrics.cardHeight)
                    .opacity(isDrillSource(person) ? 0 : 1)
                    .transaction { transaction in
                        if isDrillSource(person) { transaction.animation = nil }
                    }
                    .disabled(isFaceDisabled(index))
                    .focused($focus, equals: .castMember(index))
                    .accessibilityIdentifier("player-cast-face-\(person.id)")
                    .id(Self.faceID(person))
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: CastCardFrameKey.self,
                                value: [person.id: geometry.frame(in: .named(CastPanelView.space))]
                            )
                        }
                    }
                }
            }
            .scrollTargetLayout()
            .frame(height: metrics.cardHeight)
            .padding(.trailing, metrics.contentPadding)
        }
        .scrollDisabled(detailPerson != nil || restoringToIndex != nil)
        .scrollTargetBehavior(.viewAligned)
        .playerMediaRailClip(clearance: metrics.contentPadding)
    }
}

private struct CastFaceCard: View {
    @Environment(\.playerControlForeground) private var foreground
    @Environment(\.playerCardMetrics) private var metrics
    @Environment(\.isFocused) private var focused
    let person: MediaPerson
    let width: CGFloat

    private static let inset: CGFloat = 12
    static let focusScale: CGFloat = 1.10

    var body: some View {
        VStack(spacing: 12) {
            avatar
                .frame(width: headshot, height: headshot)
                .clipShape(Circle())
                .background {
                    GeometryReader { geometry in
                        Color.clear
                            .preference(
                                key: CastPhotoFrameKey.self,
                                value: [person.id: geometry.frame(in: .named(CastPanelView.space))]
                            )

                    }
                }

            VStack(spacing: 3) {
                MarqueeText(
                    text: person.name,
                    font: metrics.castNameFont,
                    isFocused: focused,
                    restingAlignment: .center
                )
                .foregroundStyle(foreground)
                if let role = person.role, !role.isEmpty {
                    MarqueeText(
                        text: role,
                        font: metrics.castRoleFont,
                        isFocused: focused,
                        restingAlignment: .center
                    )
                    .foregroundStyle(foreground.opacity(0.6))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, metrics.castVerticalInset)
        .padding(.horizontal, Self.inset)
        .frame(width: width)
        .frame(maxHeight: .infinity)
    }

    private var headshot: CGFloat { max(1, width - 2 * metrics.castHeadshotSideSpace) }

    @ViewBuilder
    private var avatar: some View {
        if let url = person.imageURL {
            FallbackAsyncImage(urls: [url], variant: .personHeadshot) { placeholder }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Circle().fill(foreground.opacity(0.12))
            Text(verbatim: initials)
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(foreground.opacity(0.7))
        }
    }

    private var initials: String {
        person.name.split(separator: " ").prefix(2)
            .compactMap(\.first).map(String.init).joined().uppercased()
    }
}

private struct CastListRow: View {
    @Environment(\.playerControlForeground) private var foreground
    @Environment(\.playerCardMetrics) private var metrics
    let person: MediaPerson

    var body: some View {
        HStack(spacing: 12) {
            CastAvatar(person: person)
                .frame(width: metrics.castHeadshot, height: metrics.castHeadshot)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text(person.name)
                    .font(metrics.castNameFont)
                    .foregroundStyle(foreground)
                    .lineLimit(1)
                if let role = person.role, !role.isEmpty {
                    Text(role)
                        .font(metrics.castRoleFont)
                        .foregroundStyle(foreground.opacity(0.6))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: metrics.castRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: metrics.panelCornerRadius - 6))
    }
}

private struct CastAvatar: View {
    @Environment(\.playerControlForeground) private var foreground
    let person: MediaPerson

    var body: some View {
        if let url = person.imageURL {
            FallbackAsyncImage(urls: [url], variant: .personHeadshot) { placeholder }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Circle().fill(foreground.opacity(0.12))
            Text(verbatim: initials)
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(foreground.opacity(0.7))
                .minimumScaleFactor(0.4)
        }
    }

    private var initials: String {
        person.name.split(separator: " ").prefix(2)
            .compactMap(\.first).map(String.init).joined().uppercased()
    }
}

private struct CastMemberDetail: View {
    @Environment(\.playerControlForeground) private var foreground
    @Environment(\.playerCardMetrics) private var metrics
    let person: MediaPerson
    let loader: PlayerCastDetailLoading?
    let onOpenPage: ((MediaPerson) -> Void)?
    let onOpenTitle: ((MediaItem) -> Void)?
    @FocusState.Binding var focus: PlayerControls.FocusSlot?
    let contentVisible: Bool
    let isExpanded: Bool
    let collapsedHeadshot: CGRect?
    let onBack: () -> Void

    private var headshot: CGFloat { contentHeight }
    private var identityWidth: CGFloat { metrics.castIdentityWidth }
    var contentHeight: CGFloat { metrics.contentHeight }
    private var backButtonLane: CGFloat {
        metrics.contentPadding * 2 + 40
    }

    private var biographyLineLimit: Int {
        let budget = contentHeight - metrics.detailChromeHeight
        return max(2, Int(budget / metrics.bodyLineHeight))
    }

    @State private var detail: PlayerCastDetail?

    var body: some View {
        Group {
            if metrics.isVertical {
                verticalBody
            } else {
                horizontalBody
            }
        }
        .animation(.easeOut(duration: 0.25), value: detail)
        .padding(metrics.contentPadding)
        .overlay(alignment: .topTrailing) {
            Button(action: onBack) {
                Image(systemName: "chevron.backward")
            }
            #if os(iOS)
            .playerTouchPanelAction()
            #else
            .buttonStyle(PlozzPanelHeaderButtonStyle())
            #endif
            .focusEffectDisabled()
            .focused($focus, equals: .castBack)
            .opacity(contentVisible ? 1 : 0)
            .padding(metrics.contentPadding)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .modifier(PlayerCardHeight(metrics: metrics))
        .background {
            PlayerOverVideoSurface(cornerRadius: metrics.panelCornerRadius, mediaGlass: true)
        }
        .task(id: person.id) { await load() }
    }

    private var verticalBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                CastAvatar(person: person)
                    .frame(width: metrics.castHeadshot, height: metrics.castHeadshot)
                    .clipShape(Circle())

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: person.name)
                        .font(metrics.titleFont)
                        .foregroundStyle(foreground)
                        .lineLimit(1)
                    if let role = person.role, !role.isEmpty {
                        Text(verbatim: role)
                            .font(metrics.castRoleFont)
                            .foregroundStyle(foreground.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: backButtonLane)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    biographyBlock(lineLimit: nil)

                    if expectsCredits {
                        Group {
                            if hasCredits, let credits = detail?.credits {
                                CastCreditsRow(
                                    items: credits,
                                    focus: $focus,
                                    onOpenTitle: onOpenTitle
                                )
                            } else {
                                CastCreditsRow(
                                    items: [],
                                    focus: $focus,
                                    onOpenTitle: nil,
                                    placeholderCount: 5
                                )
                            }
                        }
                        .opacity(contentVisible ? 1 : 0)
                    }

                    if let onOpenPage {
                        Button { onOpenPage(person) } label: {
                            HStack(spacing: 8) {
                                Text(LocalizedStringResource(
                                    "player.cast.openPersonPage",
                                    defaultValue: "See more",
                                    comment: "Button in the in-player cast card; opens the person's own page, which ends playback."
                                ))
                                Image(systemName: "chevron.forward")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .font(.system(size: 13, weight: .medium))
                        }
                        #if os(iOS)
                        .playerTouchPanelAction()
                        #else
                        .buttonStyle(PlozzPanelHeaderButtonStyle())
                        #endif
                        .focusEffectDisabled()
                        .focused($focus, equals: .castMore)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .opacity(contentVisible ? 1 : 0)
    }

    private var horizontalBody: some View {
        HStack(alignment: .top, spacing: metrics.columnSpacing) {
            identity
                // Without credits, See more sits below the tvOS focus search path
                // from Back and is unreachable with Left unless the column is a
                // focus section.
                .plozzFocusSection()
                .frame(height: contentHeight, alignment: .leading)
                .frame(
                    width: expectsCredits ? identityWidth : nil,
                    alignment: .leading
                )
                .frame(maxWidth: expectsCredits ? nil : .infinity, alignment: .leading)
                .padding(.trailing, expectsCredits ? 0 : backButtonLane)

            if expectsCredits {
                Group {
                    if hasCredits, let credits = detail?.credits {
                        CastCreditsRow(
                            items: credits,
                            focus: $focus,
                            onOpenTitle: onOpenTitle
                        )
                    } else {
                        CastCreditsRow(
                            items: [],
                            focus: $focus,
                            onOpenTitle: nil,
                            placeholderCount: 5
                        )
                    }
                }
                .frame(maxWidth: .infinity)
                .opacity(contentVisible ? 1 : 0)
                .padding(.trailing, backButtonLane)
            }
        }
        .frame(height: contentHeight, alignment: .topLeading)
    }

    private func load() async {
        detail = nil
        let opened = Date()
        var first = true
        guard let loader else { return }
        for await loaded in loader(person) {
            guard !Task.isCancelled else { return }
            detail = loaded
            PersonDiagnostics.emit(
                "pane.\(first ? "first" : "update") name=\(person.name) "
                + "credits=\(loaded.credits.count) "
                + "bio=\(loaded.biography == nil ? "no" : "yes") "
                + "ms=\(Int(Date().timeIntervalSince(opened) * 1000))"
            )
            first = false
        }
    }

    private var expectsCredits: Bool {
        if let detail, detail.isComplete { return !detail.credits.isEmpty }
        return true
    }

    private var hasCredits: Bool { !(detail?.credits.isEmpty ?? true) }

    @ViewBuilder
    private func biographyBlock(lineLimit: Int?) -> some View {
            if let biography = detail?.biography, !biography.isEmpty {
                Text(verbatim: biography)
                    .font(metrics.bodyFont)
                    .foregroundStyle(foreground.opacity(0.82))
                    .lineSpacing(2)
                    .lineLimit(lineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            } else if detail?.isComplete == true, detail?.isEmpty == true {
                Text(LocalizedStringResource(
                    "player.cast.noDetails",
                    defaultValue: "No further details available.",
                    comment: "Shown in the in-player cast card when no source has a biography or other titles for this person."
                ))
                .font(metrics.bodyFont)
                .foregroundStyle(foreground.opacity(0.5))
                .padding(.top, 12)
            } else if let life = detail?.lifeSummary, !life.isEmpty {
                Text(verbatim: life)
                    .font(metrics.bodyFont)
                    .foregroundStyle(foreground.opacity(0.72))
                    .lineLimit(2)
                    .padding(.top, 12)
            }
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: metrics.columnSpacing) {
            avatar
                .frame(width: headshot, height: headshot)
                .clipShape(Circle())
                .scaleEffect(headshotScale, anchor: .topLeading)
                .offset(x: headshotOffset.width, y: headshotOffset.height)
                .animation(CastPanelView.drill, value: isExpanded)

            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: person.name)
                    .font(metrics.titleFont)
                    .foregroundStyle(foreground)
                    .lineLimit(2)
                    .minimumScaleFactor(1)
                biographyBlock(lineLimit: biographyLineLimit)
                if let onOpenPage {
                    Button { onOpenPage(person) } label: {
                        HStack(spacing: 8) {
                            Text(LocalizedStringResource(
                                "player.cast.openPersonPage",
                                defaultValue: "See more",
                                comment: "Button in the in-player cast card; opens the person's own page, which ends playback."
                            ))
                            Image(systemName: "chevron.forward")
                                .font(.system(size: 18, weight: .semibold))
                        }
                        .font(metrics.captionFont)
                    }
                    #if os(iOS)
                    .playerTouchPanelAction()
                    #else
                    .buttonStyle(PlozzPanelHeaderButtonStyle())
                    #endif
                    .focusEffectDisabled()
                    .focused($focus, equals: .castMore)
                    // With no credits, Right can't reach Back by geometry
                    // alone. Making Back a focus section changes initial focus
                    // and can immediately close the pane.
                    .plozzMoveCommand { direction in
                        if direction == .right { focus = .castBack }
                    }
                    .padding(.top, 14)
                }
            }
            .opacity(contentVisible ? 1 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var restingOrigin: CGPoint {
        CGPoint(x: metrics.contentPadding, y: metrics.contentPadding)
    }

    private var headshotScale: CGFloat {
        guard !isExpanded, let collapsedHeadshot else { return 1 }
        return collapsedHeadshot.width / headshot
    }

    private var headshotOffset: CGSize {
        guard !isExpanded, let collapsedHeadshot else { return .zero }
        return CGSize(
            width: collapsedHeadshot.minX - restingOrigin.x,
            height: collapsedHeadshot.minY - restingOrigin.y
        )
    }

    @ViewBuilder
    private var avatar: some View {
        if let url = person.imageURL {
            FallbackAsyncImage(urls: [url], variant: .personHeadshot) { placeholder }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        Circle().fill(foreground.opacity(0.12))
    }
}

private struct CastCreditsRow: View {
    @Environment(\.playerCardMetrics) private var metrics
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozzSeerConnected) private var seerConnected
    let items: [MediaItem]
    @FocusState.Binding var focus: PlayerControls.FocusSlot?
    let onOpenTitle: ((MediaItem) -> Void)?
    var placeholderCount: Int?

    @State private var labelHeights: [String: CGFloat] = [:]

    @State private var viewportWidth: CGFloat = 0
    private var posterHeight: CGFloat { min(metrics.contentHeight, posterWidth * 1.5) }
    private var posterWidth: CGFloat {
        MediaRailViewport(width: viewportWidth - Self.fade, spacing: 14)
            .slot(preferred: (metrics.contentHeight * 2 / 3).rounded(), rounding: .up)
    }
    private var markInset: CGFloat { max(6, posterWidth * 0.035) }
    private static let focusScale: CGFloat = 1.06
    private static let fade: CGFloat = 64
    private var cornerRadius: CGFloat {
        PlozzTheme.Metrics.playerPanelCornerRadius - metrics.contentPadding
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                content
            }
            .scrollTargetLayout()
        }
        .frame(height: metrics.contentHeight)
        .mediaRailViewportWidth($viewportWidth, horizontalContentMargins: 2 * Self.fade)
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, Self.fade, for: .scrollContent)
        // On tvOS the mask clips the sides but allows focused posters to grow vertically.
        // Touch layouts need the scroll view's clip to keep posters inside the card.
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizontalEdgeFadeMask(
            fadeWidth: Self.fade,
            verticalOverhang: liftOverhang
        )
        .onPreferenceChange(CastCreditLabelHeightKey.self) { labelHeights = $0 }
    }

    private var liftOverhang: CGFloat {
        #if os(tvOS)
        return (posterHeight * (Self.focusScale - 1) / 2).rounded(.up) + 2
        #else
        return 0
        #endif
    }


    @ViewBuilder
    private var content: some View {
        if let placeholderCount {
            ForEach(0..<placeholderCount, id: \.self) { index in
                CastCreditPlaceholderTile(
                    width: posterWidth,
                    height: posterHeight,
                    cornerRadius: cornerRadius,
                    delay: Double(index) * 0.08
                )
            }
        } else {
            realContent
        }
    }

    @ViewBuilder
    private var realContent: some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isFocused = focus == .castCredit(index)
                let libraryMark = MediaLibraryMark.mark(for: item, seerConnected: seerConnected)
                Button { onOpenTitle?(item) } label: {
                    poster(for: item)
                        .frame(width: posterWidth, height: posterHeight)
                        .overlay(alignment: .top) {
                            if libraryMark != nil {
                                MediaArtworkChromeScrim(top: true, bottom: false)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if let libraryMark {
                                MediaLibraryMarkView(
                                    mark: libraryMark,
                                    size: MediaLibraryMarkView.size(forCardWidth: posterWidth)
                                )
                                .padding(markInset)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            captionScrim(
                                shown: isFocused,
                                labelHeight: labelHeights[item.id] ?? 0
                            )
                        }
                        .overlay(alignment: .bottom) { titleLabel(item, shown: isFocused) }
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .animation(.easeOut(duration: 0.2), value: isFocused)
                }
                .buttonStyle(PlayerOverVideoCardStyle(
                    focused: isFocused,
                    cornerRadius: cornerRadius,
                    focusScale: Self.focusScale,
                    mediaGlass: true
                ))
                .focused($focus, equals: .castCredit(index))
                .accessibilityLabel(Text(verbatim: item.title))
                .accessibilityValue(
                    libraryMark.map { Text($0.accessibilityLabel) } ?? Text(verbatim: "")
                )
        }
    }

    @ViewBuilder
    private func poster(for item: MediaItem) -> some View {
        let source = CastPanelView.creditArtworkSource(for: item, policy: artworkPolicy)
        FallbackAsyncImage(
            references: source.references, variant: .posterCard,
            artworkPolicy: source.policy,
            asyncFallbackURL: { await CastPanelView.creditArtworkLookup(for: item) },
            pinIdentity: source.itemIdentity
        ) {
            titleTile(item)
        }
    }

    private func captionScrim(shown: Bool, labelHeight: CGFloat) -> some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .black.opacity(0.12), location: 0.314),
                .init(color: .black.opacity(0.48), location: 0.6),
                .init(color: .black.opacity(0.80), location: 0.829),
                .init(color: .black.opacity(0.88), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: max(labelHeight, Self.singleLineLabelHeight) + Self.scrimRamp)
        .frame(maxWidth: .infinity)
        .opacity(shown ? 1 : 0)
    }

    private static let singleLineLabelHeight: CGFloat = 38
    private static let scrimRamp: CGFloat = 109

    private func titleLabel(_ item: MediaItem, shown: Bool) -> some View {
        Text(verbatim: item.title)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(4)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 7)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: CastCreditLabelHeightKey.self,
                        value: [item.id: geometry.size.height]
                    )
                }
            }
            .opacity(shown ? 1 : 0)
    }

    private func titleTile(_ item: MediaItem) -> some View {
        ZStack {
            Rectangle().fill(.white.opacity(0.14))
            Text(verbatim: item.title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(6)
        }
    }
}

private struct CastCreditLabelHeightKey: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct CastPhotoFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct CastCardFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct CastCreditPlaceholderTile: View {
    @Environment(\.playerControlForeground) private var foreground
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    let delay: Double

    @State private var dim = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(foreground.opacity(dim ? 0.05 : 0.11))
            .frame(width: width, height: height)
            .animation(
                .easeInOut(duration: 0.9).repeatForever(autoreverses: true).delay(delay),
                value: dim
            )
            .onAppear { dim = true }
    }
}

#endif
