import CoreModels
import Observation
import SwiftUI

public enum PINLayout {
    public static var badgeSize: CGFloat { PINMetrics.badgeSize }
}

enum PINMetrics {
    #if os(iOS)
    static let identitySpacing: CGFloat = 16
    #else
    static let identitySpacing: CGFloat = 14
    #endif

    #if os(tvOS)
    static let horizontalPadding: CGFloat = 110
    static let badgeSize: CGFloat = 72
    static let keyDiameter: CGFloat = 108
    static let keySpacing: CGFloat = 22
    static let dotSize: CGFloat = 30
    #else
    static let horizontalPadding: CGFloat = 24
    static let badgeSize: CGFloat = 48
    static let keyDiameter: CGFloat = 74
    static let keySpacing: CGFloat = 16
    static let dotSize: CGFloat = 24
    #endif

    #if os(tvOS)
    static let titleFont: Font = .system(size: 64, weight: .bold)
    static let subtitleFont: Font = .title3
    static let nameFont: Font = .title3.weight(.semibold)
    static let proseMaxWidth: CGFloat = 720
    #else
    static let titleFont: Font = .title2.weight(.bold)
    static let subtitleFont: Font = .body
    static let nameFont: Font = .headline
    static let proseMaxWidth: CGFloat = .infinity
    #endif

    static var deleteKeyWidth: CGFloat { keyDiameter * 2 + keySpacing }

    static var padWidth: CGFloat { keyDiameter * 3 + keySpacing * 2 }

    #if os(tvOS)
    static let proseColumnWidth: CGFloat = 720
    static let columnGap: CGFloat = 120
    static var compositionWidth: CGFloat { proseColumnWidth + columnGap + padWidth }
    #endif
}

public struct PINSequenceStep: Equatable, Sendable {
    public let current: Int
    public let total: Int

    public init(current: Int, total: Int) {
        self.current = current
        self.total = total
    }
}

public enum PINEntryAvailability: Equatable, Sendable {
    case checking
    case available
    case unavailable
}

public struct PINEntryScaffold<Badge: View>: View {
    public let title: LocalizedStringResource
    public var subtitle: LocalizedStringResource?
    public let name: Text
    public let showsLock: Bool
    public let errorMessage: LocalizedStringResource?
    public let isSubmitting: Bool
    public let availability: PINEntryAvailability
    public let onRetry: () -> Void
    public var footnote: LocalizedStringResource?
    /// Let the host choose the layout. Near the settings column's width limit, ViewThatFits can
    /// oscillate between candidates and freeze the PIN screen.
    public var isCompact: Bool = false
    public var showsIdentity: Bool = true
    public var sequenceStep: PINSequenceStep?
    public let onSubmit: (String) -> Void
    public let onCancel: () -> Void
    @ViewBuilder public let badge: () -> Badge

    @Environment(\.themePalette) private var palette
    @Environment(\.pinProfileTransition) private var profileTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entry = PINEntryState()

    public init(
        title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        name: Text,
        showsLock: Bool = false,
        errorMessage: LocalizedStringResource? = nil,
        isSubmitting: Bool = false,
        availability: PINEntryAvailability = .available,
        onRetry: @escaping () -> Void = {},
        footnote: LocalizedStringResource? = nil,
        sequenceStep: PINSequenceStep? = nil,
        isCompact: Bool = false,
        showsIdentity: Bool = true,
        onSubmit: @escaping (String) -> Void,
        onCancel: @escaping () -> Void,
        @ViewBuilder badge: @escaping () -> Badge
    ) {
        self.title = title
        self.subtitle = subtitle
        self.name = name
        self.showsLock = showsLock
        self.errorMessage = errorMessage
        self.isSubmitting = isSubmitting
        self.availability = availability
        self.onRetry = onRetry
        self.footnote = footnote
        self.sequenceStep = sequenceStep
        self.isCompact = isCompact
        self.showsIdentity = showsIdentity
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        self.badge = badge
    }

    public var body: some View {
        ZStack {
            AppBackground(palette: palette)
                .ignoresSafeArea()
                .opacity(profileTransition == nil ? 1 : 0)

            if let profileTransition {
                PINProfileEntryLayout(
                    transition: profileTransition, title: title, name: name, showsLock: showsLock,
                    availability: availability, isSubmitting: isSubmitting, errorMessage: errorMessage,
                    footnote: footnote, sequenceStep: sequenceStep,
                    onRetry: onRetry, onCancel: cancelEntry,
                    badge: badge, pad: { padColumn }
                )
            } else if availability != .available {
                PINRequirementCheckView(
                    name: name, availability: availability, errorMessage: errorMessage,
                    onRetry: onRetry, onCancel: cancelEntry
                )
            } else {
                #if os(tvOS)
                if isCompact {
                    VStack(spacing: 28) {
                        prose(centered: true)
                        padColumn
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 28)
                } else {
                    HStack(alignment: .center, spacing: PINMetrics.columnGap) {
                        prose(centered: false)
                            .frame(width: PINMetrics.proseColumnWidth, alignment: .leading)
                        padColumn
                    }
                    .frame(maxWidth: PINMetrics.compositionWidth, maxHeight: .infinity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, PINMetrics.horizontalPadding)
                }
                #else
                GeometryReader { proxy in
                    if usesTwoColumnLayout(proxy.size) {
                        HStack(alignment: .center, spacing: 56) {
                            prose(centered: false)
                                .frame(width: 360, alignment: .leading)
                            VStack(spacing: 24) {
                                padColumn
                                Button("Cancel", action: cancelEntry)
                                    .plozzActionButton(role: .secondary)
                            }
                        }
                        .frame(maxWidth: 780, maxHeight: .infinity)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 40)
                    } else {
                        VStack(spacing: 32) {
                            Spacer(minLength: 0)
                            prose(centered: true)
                                .frame(maxWidth: .infinity, alignment: .center)
                            padColumn
                            Spacer(minLength: 0)
                            Button("Cancel", action: cancelEntry)
                                .plozzActionButton(role: .secondary)
                                .padding(.bottom, 24)
                        }
                        .padding(.horizontal, PINMetrics.horizontalPadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                #endif
            }
        }
        #if os(tvOS)
        .onExitCommand(perform: cancelEntry)
        #endif
        .onDisappear(perform: entry.reset)
        .onChange(of: availability) { _, newValue in
            if newValue != .available { entry.reset() }
        }
        .onChange(of: errorMessage) { _, newValue in
            if newValue != nil { entry.reset() }
        }
    }

    // MARK: Prose column

    private func prose(centered: Bool) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 20) {
            if let sequenceStep, sequenceStep.total > 1 {
                PINSequenceIndicator(step: sequenceStep)
                    .padding(.bottom, 4)
            }

            Text(title)
                .accessibilityIdentifier("pin-entry-title")
                .font(PINMetrics.titleFont)
                .foregroundStyle(palette.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(centered ? .center : .leading)

            if let subtitle {
                Text(subtitle)
                    .font(PINMetrics.subtitleFont)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(centered ? .center : .leading)
            }

            if showsIdentity {
                HStack(spacing: PINMetrics.identitySpacing) {
                    badge()
                        .clipShape(Circle())
                    PINIdentityName(name: name, showsLock: showsLock)
                        .font(PINMetrics.nameFont)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                }
                #if os(iOS)
                .modifier(PINInlineSubmission(isSubmitting, diameter: 12, relativeTo: .headline))
                #endif
                .padding(.top, 4)
            }

            (errorMessage.map(Text.init) ?? Text(verbatim: " "))
                .font(.callout)
                .foregroundStyle(errorMessage == nil ? Color.clear : .red)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(centered ? .center : .leading)

            if let footnote {
                Label {
                    Text(footnote)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .foregroundStyle(palette.secondaryText)
            }
        }

        .frame(
            maxWidth: PINMetrics.proseMaxWidth,
            alignment: centered ? .center : .leading
        )
    }

    private func usesTwoColumnLayout(_ size: CGSize) -> Bool {
        size.width >= 760 && size.height >= 620
    }

    // MARK: Pad column

    private var animatesKeyEntrance: Bool {
        #if os(tvOS)
        false
        #else
        profileTransition != nil
        #endif
    }

    @ViewBuilder private var entryProgress: some View {
        let dots = PINProgressDots(filledCount: isSubmitting
            ? max(entry.pin.count, entry.submittedDigitCount) : entry.pin.count)
        #if os(iOS)
        if !showsIdentity, profileTransition == nil {
            dots.modifier(PINInlineSubmission(isSubmitting, diameter: 12, relativeTo: .headline))
        } else {
            dots
        }
        #else
        HStack(spacing: 18) {
            dots
            if isSubmitting { ProgressView().controlSize(.large) }
        }
        #endif
    }

    @ViewBuilder
    private var padColumn: some View {
        VStack(spacing: 28) {
            entryProgress
                .modifier(PINKeyEntrance(enabled: animatesKeyEntrance, position: 0, reduceMotion: reduceMotion))
            PINDialPad(
                animatesEntrance: animatesKeyEntrance,
                onDigit: appendDigit, onDelete: deleteDigit
            )
                .disabled(isSubmitting || entry.isCommitting)
                .opacity(isSubmitting ? 0.5 : 1.0)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    // MARK: Entry

    private func appendDigit(_ d: String) {
        guard !isSubmitting else { return }
        entry.appendDigit(d, onSubmit: onSubmit)
    }

    private func cancelEntry() {
        entry.reset()
        onCancel()
    }

    private func deleteDigit() {
        guard !isSubmitting else { return }
        entry.deleteDigit()
    }
}

#if os(iOS)
struct PINInlineSubmission: ViewModifier {
    let isSubmitting: Bool
    @ScaledMetric private var diameter: CGFloat
    @Environment(\.themePalette) private var palette

    init(_ isSubmitting: Bool, diameter: CGFloat, relativeTo style: Font.TextStyle) {
        self.isSubmitting = isSubmitting
        _diameter = ScaledMetric(wrappedValue: diameter, relativeTo: style)
    }

    func body(content: Content) -> some View {
        let side = diameter
        HStack(spacing: side / 2) {
            Color.clear.frame(width: side, height: side).accessibilityHidden(true)
            content
            ZStack {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.regular)
                        .fixedSize()
                        .visualEffect { effect, geometry in
                            effect.scaleEffect(side / max(geometry.size.width, 1))
                        }
                        .tint(palette.secondaryText)
                        .accessibilityLabel("Loading")
                }
            }
            .frame(width: side, height: side)
        }
    }
}
#endif

struct PINIdentityName: View {
    let name: Text
    let showsLock: Bool

    var body: some View {
        #if os(iOS)
        HStack(spacing: 4) {
            name
            if showsLock {
                Image(systemName: "lock.fill")
                    .imageScale(.small)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(showsLock ? Text(ProfileLockCopy.title) : Text(verbatim: ""))
        #else
        (showsLock
            ? name + Text(verbatim: " ") + Text(Image(systemName: "lock.fill")).font(.caption2)
            : name)
            .accessibilityLabel(name)
            .accessibilityValue(showsLock ? Text(ProfileLockCopy.title) : Text(verbatim: ""))
        #endif
    }
}

@MainActor @Observable
final class PINEntryState {
    private(set) var pin = ""
    private(set) var submittedDigitCount = 0
    private(set) var isCommitting = false
    @ObservationIgnored private var commitTask: Task<Void, Never>?

    func appendDigit(_ d: String, onSubmit: @escaping @MainActor (String) -> Void) {
        guard !isCommitting else { return }
        guard d.count == 1, d.first?.isNumber == true else { return }
        guard pin.count < ProfileLock.pinLength else { return }
        pin.append(d)
        if pin.count == ProfileLock.pinLength {
            let entered = pin
            isCommitting = true
            commitTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled, let self else { return }
                self.submittedDigitCount = self.pin.count
                self.pin = ""
                self.isCommitting = false
                self.commitTask = nil
                onSubmit(entered)
            }
        }
    }

    func reset() {
        commitTask?.cancel()
        commitTask = nil
        pin = ""
        submittedDigitCount = 0
        isCommitting = false
    }

    func deleteDigit() {
        guard !isCommitting else { return }
        if !pin.isEmpty { pin.removeLast() }
    }
}

private struct PINRequirementCheckView: View {
    let name: Text
    let availability: PINEntryAvailability
    let errorMessage: LocalizedStringResource?
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            name
                .font(PINMetrics.nameFont)
                .plozzForeground(.primary)
            ContentStateView<Bool, EmptyView>(
                state: availability == .checking ? .loading : .failed(.serverUnreachable),
                errorMessage: errorMessage,
                onRetry: onRetry,
                loadingContent: {
                    ProgressView()
                        .accessibilityLabel("Loading")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                },
                content: { _ in EmptyView() }
            )
            Button("Cancel", action: onCancel)
                .plozzActionButton(role: .secondary)
        }
        .padding(PINMetrics.horizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("pin-requirement-check")
    }
}

struct PINSequenceIndicator: View {
    let step: PINSequenceStep

    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 7) {
                ForEach(1 ... step.total, id: \.self) { index in
                    Capsule()
                        .fill(
                            index <= step.current
                                ? ThemePalette.brandBlue
                                : palette.secondaryText.opacity(0.28)
                        )
                        .frame(width: 42, height: 6)
                }
            }
            Text("PIN \(step.current) of \(step.total)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
                .textCase(.uppercase)
                .tracking(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("PIN \(step.current) of \(step.total)")
    }
}

public struct PINProgressDots: View {
    public let filledCount: Int

    @Environment(\.themePalette) private var palette

    public init(filledCount: Int) { self.filledCount = filledCount }

    public var body: some View {
        HStack(spacing: 18) {
            ForEach(0 ..< ProfileLock.pinLength, id: \.self) { idx in
                let filled = idx < filledCount
                Circle()
                    .strokeBorder(palette.secondaryText.opacity(0.75), lineWidth: 2)
                    .background(Circle().fill(filled ? palette.primaryText : .clear))
                    .frame(width: PINMetrics.dotSize, height: PINMetrics.dotSize)
                    .scaleEffect(filled ? 1.0 : 0.9)
                    .animation(.spring(response: 0.26, dampingFraction: 0.55), value: filled)
            }
        }
        .accessibilityLabel("PIN progress: \(filledCount) of \(ProfileLock.pinLength)")
    }
}

public struct PINDialPad: View {
    public let animatesEntrance: Bool
    public let onDigit: (String) -> Void
    public let onDelete: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(tvOS)
    @Environment(\.pinProfileTransition) private var profileTransition
    @FocusState private var firstProfileKeyFocused: Bool
    #endif

    public init(
        animatesEntrance: Bool = false,
        onDigit: @escaping (String) -> Void, onDelete: @escaping () -> Void
    ) {
        self.animatesEntrance = animatesEntrance
        self.onDigit = onDigit
        self.onDelete = onDelete
    }

    private static let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]

    private var digitFont: Font {
        PlozzTypography.font(size: PINMetrics.keyDiameter * 0.34, weight: .semibold)
    }

    @ViewBuilder
    private func digitKey(_ digit: String) -> some View {
        let key = Button { onDigit(digit) } label: {
            Text(verbatim: digit).font(digitFont)
        }
        .buttonStyle(PINKeyStyle(width: PINMetrics.keyDiameter))
        #if os(tvOS)
        if digit == "1", profileTransition?.isSource == true {
            key.focused($firstProfileKeyFocused)
                .onAppear { firstProfileKeyFocused = true }
        } else {
            key.settingsPageEntryFocus(enabled: digit == "1")
        }
        #else
        key
        #endif
    }

    public var body: some View {
        VStack(spacing: PINMetrics.keySpacing) {
            ForEach(Array(Self.rows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(spacing: PINMetrics.keySpacing) {
                    ForEach(Array(row.enumerated()), id: \.element) { columnIndex, digit in
                        digitKey(digit)
                            .modifier(PINKeyEntrance(
                                enabled: animatesEntrance, position: rowIndex * 3 + columnIndex,
                                reduceMotion: reduceMotion
                            ))
                    }
                }
            }
            HStack(spacing: PINMetrics.keySpacing) {
                Button { onDigit("0") } label: {
                    Text(verbatim: "0").font(digitFont)
                }
                .buttonStyle(PINKeyStyle(width: PINMetrics.keyDiameter))
                .modifier(PINKeyEntrance(enabled: animatesEntrance, position: 9, reduceMotion: reduceMotion))

                Button(action: onDelete) {
                    Image(systemName: "delete.backward")
                        .font(.system(size: PINMetrics.keyDiameter * 0.28, weight: .semibold))
                }
                .buttonStyle(PINKeyStyle(width: PINMetrics.deleteKeyWidth))
                .accessibilityLabel("Delete")
                .modifier(PINKeyEntrance(enabled: animatesEntrance, position: 10, reduceMotion: reduceMotion))
            }
        }
    }
}

public struct PINKeyStyle: PrimitiveButtonStyle {
    public let width: CGFloat
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    public init(width: CGFloat) { self.width = width }

    public func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, tvOS 26.0, *), !reduceTransparency {
            PINNativeKeyBody(configuration: configuration, width: width)
        } else {
            Button(role: configuration.role, action: configuration.trigger) {
                configuration.label
            }
            .buttonStyle(PINFallbackKeyStyle(width: width))
        }
    }
}

@available(iOS 26.0, tvOS 26.0, *)
private struct PINNativeKeyBody: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let width: CGFloat
    @State private var activationCount = 0

    var body: some View {
        Button(role: configuration.role) {
            activationCount += 1
            configuration.trigger()
        } label: {
            configuration.label
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(width == PINMetrics.keyDiameter ? .circle : .capsule)
        .buttonSizing(.flexible)
        .frame(width: width, height: PINMetrics.keyDiameter)
        #if os(iOS)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: activationCount)
        #endif
    }
}

private struct PINFallbackKeyStyle: ButtonStyle {
    let width: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        PINKeyBody(configuration: configuration, width: width)
    }
}

private struct PINKeyBody: View {
    let configuration: ButtonStyle.Configuration
    let width: CGFloat

    @Environment(\.isFocused) private var isFocused
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    @State private var showsPress = false
    @State private var isHovering = false
    @State private var pressCount = 0

    private var isHighlighted: Bool { isFocused || isHovering }

    private var highlightScale: CGFloat {
        if isFocused { return 1.06 }
        if isHovering { return 1.04 }
        return 1.0
    }

    private var scale: CGFloat { highlightScale * (showsPress ? 0.94 : 1.0) }

    private var pressWash: Color { isHighlighted ? .black : palette.primaryText }

    var body: some View {
        configuration.label
            .foregroundStyle(isHighlighted ? .black : palette.primaryText)
            .frame(width: width, height: PINMetrics.keyDiameter)
            .plozzGlassCard(
                cornerRadius: PINMetrics.keyDiameter / 2,
                isFocused: isHighlighted
            )
            .environment(\.plozzGradientCardSurface, gradientEnabled)
            .overlay {
                Capsule()
                    .fill(pressWash)
                    .opacity(showsPress ? 0.18 : 0)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(isHighlighted ? 0.36 : 0), radius: 20, y: 10)
            .scaleEffect(scale)
            .animation(.easeOut(duration: 0.18), value: isFocused)
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .animation(.spring(response: 0.24, dampingFraction: 0.62), value: showsPress)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed {
                    pressCount += 1
                    showsPress = true
                } else {
                    releasePress()
                }
            }
            #if !os(tvOS)
            .onHover { hovering in isHovering = hovering }
            #endif
            #if os(iOS)
            .sensoryFeedback(
                .impact(flexibility: .soft, intensity: 0.7),
                trigger: pressCount
            )
            #endif
    }

    private func releasePress() {
        let token = pressCount
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            guard pressCount == token else { return }
            showsPress = false
        }
    }
}

public struct PINBadge<Content: View>: View {
    @Environment(\.themePalette) private var palette
    @ViewBuilder public let image: () -> Content

    public init(@ViewBuilder image: @escaping () -> Content) {
        self.image = image
    }

    public var body: some View {
        ZStack {
            Circle().fill(palette.fillSubtle)
            image()
        }
        .frame(width: PINLayout.badgeSize, height: PINLayout.badgeSize)
        .clipShape(Circle())
    }
}
