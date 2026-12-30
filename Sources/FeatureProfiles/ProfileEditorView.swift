#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

public struct ProfileDraft: Equatable, Sendable {
    public var id: String?
    public var name: String
    public var avatarSymbol: String
    public var colorIndex: Int
    public var linkedAccountID: String?
    public var activeAccountIDs: [String]
    public var plexHomeUserID: String?
    public var plexHomeUserName: String?
    public var plexHomeUserAccountID: String?
    public var plexHomeUserRequiresPIN: Bool?
    public var plexHomeUserAvatarURL: String?
    public var plexHomeUserBindings: [String: PlexHomeUserBinding]?
    public var avatarImageURL: String?
    public var avatarPhotoSource: ProfilePhotoSource?
    public var avatarEmoji: String?
    public var avatarEmojiColorIndex: Int?
    public var avatarPhotoChanged: Bool

    public init(
        id: String?,
        name: String,
        avatarSymbol: String,
        colorIndex: Int,
        linkedAccountID: String? = nil,
        activeAccountIDs: [String] = [],
        plexHomeUserID: String? = nil,
        plexHomeUserName: String? = nil,
        plexHomeUserAccountID: String? = nil,
        plexHomeUserRequiresPIN: Bool? = nil,
        plexHomeUserAvatarURL: String? = nil,
        plexHomeUserBindings: [String: PlexHomeUserBinding]? = nil,
        avatarImageURL: String? = nil,
        avatarPhotoSource: ProfilePhotoSource? = nil,
        avatarEmoji: String? = nil,
        avatarEmojiColorIndex: Int? = nil,
        avatarPhotoChanged: Bool = true
    ) {
        self.id = id
        self.name = name
        self.avatarSymbol = avatarSymbol
        self.colorIndex = colorIndex
        self.linkedAccountID = linkedAccountID
        self.activeAccountIDs = activeAccountIDs
        self.plexHomeUserID = plexHomeUserID
        self.plexHomeUserName = plexHomeUserName
        self.plexHomeUserAccountID = plexHomeUserAccountID
        self.plexHomeUserRequiresPIN = plexHomeUserRequiresPIN
        self.plexHomeUserAvatarURL = plexHomeUserAvatarURL
        self.plexHomeUserBindings = plexHomeUserBindings
        self.avatarImageURL = avatarImageURL
        self.avatarPhotoSource = avatarPhotoSource
        self.avatarEmoji = avatarEmoji
        self.avatarEmojiColorIndex = avatarEmojiColorIndex
        self.avatarPhotoChanged = avatarPhotoChanged
    }

    public var declinesServerPhoto: Bool? {
        guard avatarImageURL == nil, avatarPhotoSource == nil else { return nil }
        return avatarPhotoChanged ? true : (id == nil ? false : nil)
    }

    public func applyAvatar(to profile: inout Profile) {
        // A thumbnail can change or disappear while the editor is open. Saving a name or
        // color must not restore the stale photo.
        let migratedWhileEditing = avatarPhotoSource == nil && avatarImageURL != nil && profile.avatarPhotoSource != nil
        if avatarPhotoChanged && !migratedWhileEditing
            && (avatarPhotoSource == nil || avatarPhotoSource != profile.avatarPhotoSource) {
            profile.setAvatarPhoto(avatarImageURL, source: avatarPhotoSource)
        }
        if let declinesServerPhoto { profile.avatarPhotoDeclined = declinesServerPhoto }
        profile.avatarEmoji = avatarEmoji
        profile.avatarEmojiColorIndex = avatarEmojiColorIndex
    }
}

public struct ProfileEditorView: View {
    private let editingProfile: Profile?
    private let canDelete: Bool
    private let photoSourceAccounts: [Account]
    private let plexHomeUsersFetcher: (String) async -> [PlexHomeUser]
    private let onSave: (ProfileDraft) -> Void
    private let onDelete: (() -> Void)?
    private let onCancel: () -> Void
    private let onLiveChange: ((ProfileDraft) -> Void)?
    private let ownsFullScreen: Bool
    private let isSetupStep: Bool

    private let initialName: String
    private let initialSymbol: String
    private let initialColorIndex: Int
    private let initialImageURL: String?
    private let initialEmoji: String?
    private let initialEmojiColorIndex: Int?
    private let initialMode: AvatarMode

    @Environment(\.themePalette) private var palette

    @State private var name: String
    @State private var avatarSymbol: String
    @State private var colorIndex: Int
    @State private var photo: EditorPhoto
    @State private var avatarEmoji: String?
    @State private var emojiColorIndex: Int?
    @State private var avatarMode: AvatarMode
    @State private var appliedAvatar: AppliedAvatar
    @State private var pickedAvatar = false
    @State private var photoCandidates: [ProfilePhotoCandidate] = []
    @State private var showDiscardConfirmation = false
    @State private var showDeleteConfirmation = false
    #if os(tvOS)
    @Environment(\.settingsPageBackButton) private var backButton
    #endif

    fileprivate struct AppliedAvatar: Equatable {
        var mode: AvatarMode
        var photo: EditorPhoto
    }

    fileprivate enum AvatarMode: Hashable {
        case symbol, emoji, photo

        var searchTarget: String {
            switch self {
            case .symbol: "profile-symbol"
            case .emoji: "profile-emoji"
            case .photo: "profile-photo"
            }
        }

        var searchFallbacks: [String] {
            [Self.symbol, .emoji, .photo].filter { $0 != self }.map(\.searchTarget)
                + (self == .photo ? ["profile-color"] : [])
                + (self == .emoji ? [] : ["profile-neutral-emoji"])
        }
    }

    private let osVersion = ProcessInfo.processInfo.operatingSystemVersion

    public init(
        editingProfile: Profile? = nil,
        canDelete: Bool = false,
        photoSourceAccounts: [Account] = [],
        existingColorIndices: [Int] = [],
        existingEmojiAvatars: [String] = [],
        plexHomeUsersFetcher: @escaping (String) async -> [PlexHomeUser] = { _ in [] },
        isSetupStep: Bool = false,
        onSave: @escaping (ProfileDraft) -> Void,
        onLiveChange: ((ProfileDraft) -> Void)? = nil,
        ownsFullScreen: Bool = true,
        onDelete: (() -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.editingProfile = editingProfile
        self.canDelete = canDelete
        self.photoSourceAccounts = photoSourceAccounts
        self.plexHomeUsersFetcher = plexHomeUsersFetcher
        self.onSave = onSave
        self.onLiveChange = onLiveChange
        self.ownsFullScreen = ownsFullScreen
        self.isSetupStep = isSetupStep
        self.onDelete = onDelete
        self.onCancel = onCancel

        let startName = editingProfile?.name ?? ""
        let startSymbol = editingProfile?.avatarSymbol ?? Profile.defaultAvatarSymbols[0]
        let startColor = editingProfile?.colorIndex
            ?? Profile.suggestedColorIndex(existingColorIndices: existingColorIndices)
        let startPhoto = editingProfile?.avatarImageURL
        let normalizedPhoto = (startPhoto?.isEmpty == false) ? startPhoto : nil
        let startEmoji = editingProfile?.avatarEmoji
        var normalizedEmoji = (startEmoji?.isEmpty == false) ? startEmoji : nil
        if editingProfile == nil, normalizedEmoji == nil {
            normalizedEmoji = Profile.randomAvatarEmoji(
                excluding: Set(existingEmojiAvatars)
            )
        }
        let startEmojiColor = editingProfile?.avatarEmojiColorIndex

        let startMode: AvatarMode
        if normalizedPhoto != nil || editingProfile?.avatarPhotoSource != nil {
            startMode = .photo
        } else if normalizedEmoji != nil {
            startMode = .emoji
        } else if editingProfile != nil {
            startMode = .symbol
        } else {
            startMode = .emoji
        }

        self.initialName = startName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.initialSymbol = startSymbol
        self.initialColorIndex = startColor
        self.initialImageURL = normalizedPhoto
        self.initialEmoji = normalizedEmoji
        self.initialEmojiColorIndex = startEmojiColor
        self.initialMode = startMode

        _name = State(initialValue: startName)
        _avatarSymbol = State(initialValue: startSymbol)
        _colorIndex = State(initialValue: startColor)
        _photo = State(initialValue: EditorPhoto(url: normalizedPhoto, source: editingProfile?.avatarPhotoSource))
        _avatarEmoji = State(initialValue: normalizedEmoji)
        _emojiColorIndex = State(initialValue: startEmojiColor)
        _avatarMode = State(initialValue: startMode)
        _appliedAvatar = State(initialValue: AppliedAvatar(
            mode: startMode, photo: EditorPhoto(url: normalizedPhoto, source: editingProfile?.avatarPhotoSource)))
    }

    private var isEditing: Bool { editingProfile != nil }
    private var saveTitle: LocalizedStringKey { isSetupStep ? "Continue" : (isEditing ? "Save" : "Create") }
    private var cancelTitle: LocalizedStringKey { isSetupStep && isEditing ? "Close" : "Cancel" }
    private var autoSaves: Bool { isEditing && !isSetupStep && onLiveChange != nil }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !trimmedName.isEmpty }

    private var effectiveImageURL: String? {
        avatarMode == .photo ? photo.url : nil
    }

    private var effectiveEmoji: String? {
        avatarMode == .emoji ? avatarEmoji : nil
    }

    private var effectiveEmojiColorIndex: Int? {
        avatarMode == .emoji ? emojiColorIndex : nil
    }

    private var colorApplies: Bool { avatarMode != .photo }

    private func symbolAccessibilityName(_ symbol: String) -> String {   // l10n:content — derived from the SF Symbol identifier
        symbol
            .replacingOccurrences(of: ".fill", with: "")
            .replacingOccurrences(of: ".inverse", with: "")
            .replacingOccurrences(of: "holdinghands", with: "holding hands")
            .replacingOccurrences(of: "gamecontroller", with: "game controller")
            .replacingOccurrences(of: "soccerball", with: "soccer ball")
            .replacingOccurrences(of: "puzzlepiece", with: "puzzle piece")
            .replacingOccurrences(of: "paintpalette", with: "paint palette")
            .replacingOccurrences(of: "pawprint", with: "paw print")
            .replacingOccurrences(of: ".", with: " ")
            .localizedCapitalized
    }

    private var currentDraft: ProfileDraft {
        ProfileDraft(
            id: editingProfile?.id,
            name: trimmedName,
            avatarSymbol: avatarSymbol,
            colorIndex: colorIndex,
            linkedAccountID: editingProfile?.linkedAccountID,
            activeAccountIDs: [],
            plexHomeUserID: editingProfile?.plexHomeUserID,
            plexHomeUserName: editingProfile?.plexHomeUserName,
            plexHomeUserAccountID: editingProfile?.plexHomeUserAccountID,
            plexHomeUserRequiresPIN: editingProfile?.plexHomeUserRequiresPIN,
            plexHomeUserAvatarURL: editingProfile?.plexHomeUserAvatarURL,
            plexHomeUserBindings: editingProfile?.plexHomeUserBindings,
            avatarImageURL: effectiveImageURL,
            avatarPhotoSource: avatarMode == .photo ? photo.source : nil,
            avatarEmoji: effectiveEmoji,
            avatarEmojiColorIndex: effectiveEmojiColorIndex,
            avatarPhotoChanged: pickedAvatar || currentAvatar != appliedAvatar
        )
    }

    private var isDirty: Bool {
        pickedAvatar || trimmedName != initialName
            || avatarSymbol != initialSymbol
            || colorIndex != initialColorIndex
            || effectiveImageURL != initialImageURL
            || (avatarMode == .photo ? photo.source : nil) != editingProfile?.avatarPhotoSource
            || effectiveEmoji != initialEmoji
            || effectiveEmojiColorIndex != initialEmojiColorIndex
    }

    public var body: some View {
        #if os(tvOS)
        tvOSBody
        #else
        iOSBody
        #endif
    }

    #if os(tvOS)

    private static let columnGap: CGFloat = 48
    private static let pickerInset: CGFloat = 28
    private static var emojiRailDividerBleed: CGFloat { columnGap + pickerInset }
    private static let emojiRailTrailingBleed: CGFloat = 16

    private var tvOSBody: some View {
        ZStack {
            AppBackground(palette: palette).ignoresSafeArea()

            HStack(alignment: .top, spacing: Self.columnGap) {
                // Deep in the symbol grid, no swatch may line up with the focused
                // row. Focus sections let Left still reach the other column.
                previewColumn
                    .focusSection()
                Rectangle()
                    .fill(palette.cardBorder)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                pickerColumn
                    .focusSection()
            }
            .padding(.horizontal, 72)
            .padding(.vertical, 24)
        }
        // In Settings, hiding the tab bar changes the available size during navigation. A
        // fixed full-screen minimum can trap SwiftUI in a layout loop.
        .frame(
            minWidth: ownsFullScreen ? 1720 : nil,
            minHeight: ownsFullScreen ? 960 : nil
        )
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .task(id: photoSourceAccounts) { await loadPhotoCandidates() }
        .onChange(of: currentDraft) { _, draft in
            if autoSaves { applyLive(draft) }
        }
        .onExitCommand(perform: handleExit)
        .alert("Discard changes?", isPresented: $showDiscardConfirmation) {
            Button("Discard", role: .destructive, action: onCancel)
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("You've made changes that haven't been saved. Going back now will lose them.")
        }
        .alert("Delete this profile?", isPresented: $showDeleteConfirmation) {
            Button("Delete Profile", role: .destructive) { onDelete?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deleting removes this profile's preferences (theme, subtitles, spoilers, Trakt) and which servers it includes. Signed-in server accounts stay in the household pool.")
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 20) {
            if let backButton {
                backButton.fixedSize()
            }
            if canDelete, onDelete != nil {
                deleteButton
            }
            Spacer(minLength: 24)
            if autoSaves {
                Button("Revert All Changes", action: revertAll)
                    .plozzGlassPillButton()
                    .disabled(!isDirty)
                Button("Done", action: onCancel)
                    .plozzGlassPillButton(isSelected: true)
            } else {
                Button(cancelTitle, action: attemptCancel)
                    .plozzGlassPillButton()
                Button(saveTitle, action: save)
                    .plozzGlassPillButton(isSelected: true)
                    .disabled(!canSave)
            }
        }
        .controlSize(.regular)
        .focusSection()
    }

    private var deleteButton: some View {
        Button(role: .destructive) {
            showDeleteConfirmation = true
        } label: {
            Label("Delete Profile", systemImage: "trash")
        }
        .labelStyle(.iconOnly)
        .plozzGlassPillButton(shape: .circle)
        .buttonBorderShape(.circle)
    }

    #endif

    // MARK: Exit / discard / revert

    private var currentAvatar: AppliedAvatar {
        AppliedAvatar(mode: avatarMode,
                      photo: EditorPhoto(url: effectiveImageURL, source: avatarMode == .photo ? photo.source : nil))
    }

    private func avatarSelection<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(get: { binding.wrappedValue }, set: {
            pickedAvatar = true
            binding.wrappedValue = $0
        })
    }

    private func applyLive(_ draft: ProfileDraft) {
        onLiveChange?(draft)
        if draft.avatarPhotoChanged {
            appliedAvatar = currentAvatar
            pickedAvatar = false
        }
    }

    private func handleExit() {
        if autoSaves { onCancel() } else { attemptCancel() }
    }

    private func attemptCancel() {
        if isSetupStep, isEditing, canSave, let onLiveChange {
            if isDirty { applyLive(currentDraft) }
            onCancel()
        } else if isDirty {
            showDiscardConfirmation = true
        } else {
            onCancel()
        }
    }

    private func revertAll() {
        name = initialName
        avatarSymbol = initialSymbol
        colorIndex = initialColorIndex
        photo = EditorPhoto(url: initialImageURL, source: editingProfile?.avatarPhotoSource)
        avatarEmoji = initialEmoji
        emojiColorIndex = initialEmojiColorIndex
        avatarMode = initialMode
    }

    // MARK: Left column — always-visible live preview + colour

    #if os(tvOS)

    private var previewColumn: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(spacing: 18) {
                Text("PREVIEW")
                    .font(.caption.weight(.bold))
                    .tracking(3)
                    .foregroundStyle(palette.secondaryText)

                ProfileAvatarView(profile: previewProfile, size: 160)
                    .shadow(color: .black.opacity(0.3), radius: 20, y: 10)

                previewName
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)

                Text(previewSubtitle)
                    .font(.headline)
                    .foregroundStyle(palette.secondaryText)
            }
            .frame(maxWidth: .infinity)

            if colorApplies {
                colorSection
            }
        }
        .frame(width: 460, alignment: .leading)
    }

    #endif

    private var previewProfile: Profile {
        Profile(
            id: editingProfile?.id ?? "preview",
            name: trimmedName,
            avatarSymbol: avatarSymbol,
            colorIndex: colorIndex,
            avatarImageURL: effectiveImageURL,
            avatarEmoji: effectiveEmoji,
            avatarEmojiColorIndex: effectiveEmojiColorIndex
        )
    }

    private var previewName: Text {
        guard trimmedName.isEmpty else { return Text(verbatim: trimmedName) }
        return isEditing ? Text("Profile") : Text("New Profile")
    }

    private var previewSubtitle: LocalizedStringResource {
        switch avatarMode {
        case .photo:
            return effectiveImageURL != nil ? "Borrowed photo" : "No photo chosen yet"
        case .emoji:
            return "Emoji avatar"
        case .symbol:
            return "Symbol avatar"
        }
    }

    // MARK: Right column — scrolling editor

    #if os(tvOS)

    private var pickerColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                SettingsPageHeader(Text(isEditing ? "Edit Profile" : "New Profile"))
                    .environment(\.settingsPageBackButton, nil)
                headerRow
                nameSection
                avatarSection
            }
            .padding(.horizontal, Self.pickerInset)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
    }

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("Name")
            ProfileNameField(name: $name)
        }
    }

    private var avatarSection: some View {
        VStack(alignment: .leading, spacing: 24) {
            sectionHeader("Avatar")
            SettingsOptionPicker(
                options: [AvatarMode.emoji, AvatarMode.photo, AvatarMode.symbol],
                selection: avatarSelection($avatarMode),
                icon: { mode in
                    switch mode {
                    case .emoji: return "face.dashed"
                    case .photo: return "photo.fill"
                    case .symbol: return "face.smiling"
                    }
                },
                title: { mode in
                    switch mode {
                    case .emoji: return "Emoji"
                    case .photo: return "Photo"
                    case .symbol: return "Symbol"
                    }
                }
            )
            .settingsSearchAnchor("profile-avatar-mode", fallbackFor: avatarMode.searchFallbacks)

            switch avatarMode {
            case .symbol: symbolCategoriesSection.settingsSearchAnchor("profile-symbol")
            case .emoji: emojiCategoriesSection.settingsSearchAnchor("profile-emoji")
            case .photo: photoSection.settingsSearchAnchor("profile-photo")
            }
        }
    }

    // MARK: Symbols

    private var symbolCategoriesSection: some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(Profile.avatarSymbolCategories) { category in
                VStack(alignment: .leading, spacing: 16) {
                    categoryHeader(category.title)
                    symbolRows(for: category.symbols)
                }
            }
        }
    }

    @ViewBuilder
    private func symbolRows(for symbols: [String]) -> some View {
        let perRow = 8
        let rows = stride(from: 0, to: symbols.count, by: perRow).map {
            Array(symbols[$0..<min($0 + perRow, symbols.count)])
        }
        VStack(spacing: 18) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 18) {
                    ForEach(row, id: \.self) { symbol in
                        symbolTile(symbol).frame(maxWidth: .infinity)
                    }
                    if row.count < perRow {
                        ForEach(0..<(perRow - row.count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }

    private func symbolTile(_ symbol: String) -> some View {
        let isSelected = symbol == avatarSymbol
        let diameter: CGFloat = 92
        return Button {
            pickedAvatar = true
            avatarSymbol = symbol
        } label: {
            ZStack {
                Circle().fill(isSelected
                    ? AnyShapeStyle(ProfileTileColor.color(forIndex: colorIndex))
                    : AnyShapeStyle(palette.cardSurface))
                Image(systemName: symbol)
                    .font(.system(size: 46, weight: .semibold))
                    .foregroundStyle(isSelected
                        ? ProfileTileColor.legibleForeground(forIndex: colorIndex)
                        : palette.primaryText)
            }
            .frame(width: diameter, height: diameter)
            .overlay { Circle().strokeBorder(palette.cardBorder, lineWidth: 1) }
            .overlay(alignment: .bottomTrailing) { selectionBadge(isSelected) }
        }
        .plozzCardFocusButtonStyle(
            CircularSelectionButtonStyle(diameter: diameter), cornerRadius: diameter / 2,
            contentSuppliesProjection: true
        )
        .plozzCircularFocusStyle()
        .accessibilityLabel(Text(symbolAccessibilityName(symbol)))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Emoji

    private var emojiCategoriesSection: some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(Profile.avatarEmojiCategories) { category in
                let available = category.availableEmojis(
                    osMajor: osVersion.majorVersion,
                    osMinor: osVersion.minorVersion
                ).map(\.value)
                if !available.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        categoryHeader(category.title)
                        emojiRows(for: available)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func emojiRows(for emojis: [String]) -> some View {
        let shadowClearance =
            PlozzTheme.Metrics.railShadowLiftAllowance
            + PlozzTheme.Metrics.railShadowFixedExtent
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                ForEach(emojis, id: \.self) { emoji in
                    emojiTile(emoji)
                }
            }
            .padding(.leading, Self.emojiRailDividerBleed)
            .padding(.vertical, shadowClearance)
        }
        .horizontalEdgeFadeMask(
            fadeWidth: 28,
            verticalOverhang: shadowClearance
        )
        .padding(.leading, -Self.emojiRailDividerBleed)
        .padding(.trailing, -Self.emojiRailTrailingBleed)
        .padding(.vertical, 12 - shadowClearance)
    }

    private func emojiTile(_ emoji: String) -> some View {
        let isSelected = emoji == avatarEmoji
        let diameter: CGFloat = 92
        return Button {
            pickedAvatar = true
            avatarEmoji = emoji
        } label: {
            ZStack {
                Circle().fill(palette.cardSurface)
                Text(emoji)
                    .font(.system(size: 44))
            }
            .frame(width: diameter, height: diameter)
            .overlay { Circle().strokeBorder(palette.cardBorder, lineWidth: 1) }
            .overlay(alignment: .bottomTrailing) { selectionBadge(isSelected) }
        }
        .plozzCardFocusButtonStyle(
            CircularSelectionButtonStyle(diameter: diameter), cornerRadius: diameter / 2,
            contentSuppliesProjection: true
        )
        .plozzCircularFocusStyle()
        .accessibilityLabel(Text("Emoji \(emoji)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
    @ViewBuilder
    private func selectionBadge(_ isSelected: Bool) -> some View {
        if isSelected {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 34, weight: .bold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(palette.onAccent, palette.accent)
                .background(Circle().fill(.white).padding(5))
                .offset(x: 4, y: 4)
        }
    }

    // MARK: Colors

    private var colorSection: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 8)
        let emojiMode = avatarMode == .emoji
        return VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Color")
            if emojiMode {
                HStack(spacing: 12) {
                    neutralSwatch
                    Text("No color")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    Spacer(minLength: 0)
                }
            }
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(0..<ProfileTileColor.palette.count, id: \.self) { index in
                    colorSwatch(index, emojiMode: emojiMode)
                }
            }
        }
    }

    private var neutralSwatch: some View {
        ColorSwatchButton(
            title: "Neutral background", color: .gray.opacity(0.35), foreground: .white,
            isSelected: emojiColorIndex == nil, unselectedSymbol: "slash.circle"
        ) {
            emojiColorIndex = nil
        }
        .settingsSearchAnchor("profile-neutral-emoji", fallbackFor: emojiColorIndex == nil ? ["profile-color"] : [])
    }

    private func colorSwatch(_ index: Int, emojiMode: Bool) -> some View {
        let isSelected = emojiMode ? (emojiColorIndex == index) : (index == colorIndex)
        return ColorSwatchButton(
            title: ProfileTileColor.accessibilityName(forIndex: index),
            color: ProfileTileColor.color(forIndex: index),
            foreground: ProfileTileColor.legibleForeground(forIndex: index),
            isSelected: isSelected
        ) {
            if emojiMode { emojiColorIndex = index } else { colorIndex = index }
        }
        .settingsSearchAnchor(isSelected ? "profile-color" : "profile-color-option-\(index)")
    }

    // MARK: Photos

    @ViewBuilder
    private var photoSection: some View {
        if photoCandidates.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label("No photos to borrow yet", systemImage: "photo.on.rectangle")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Button {
                    avatarMode = .symbol
                } label: {
                    Label("Use a symbol instead", systemImage: "face.smiling")
                        .font(.headline)
                }
                .plozzGlassPillButton()
                .focusEffectDisabled()
                .padding(.top, 6)
            }
            .padding(.vertical, 8)
        } else {
            let columns = [GridItem(.adaptive(minimum: 150, maximum: 184), spacing: 26)]
            LazyVGrid(columns: columns, spacing: 26) {
                ForEach(photoCandidates) { candidate in
                    photoTile(candidate)
                }
            }
        }
    }

    private func photoTile(_ candidate: ProfilePhotoCandidate) -> some View {
        let isSelected = photo.matches(candidate)
        let diameter: CGFloat = 128
        return VStack(spacing: 10) {
            Button {
                photo = EditorPhoto(candidate)
            } label: {
                ZStack {
                    Circle().fill(palette.cardSurface)
                    FallbackAsyncImage(urls: [candidate.imageURL], variant: .posterCard) {
                        Image(systemName: "person.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())
                }
                .frame(width: diameter, height: diameter)
                .overlay { Circle().strokeBorder(palette.cardBorder, lineWidth: 1) }
                .overlay(alignment: .bottomTrailing) { selectionBadge(isSelected) }
            }
            .plozzCardFocusButtonStyle(
                CircularSelectionButtonStyle(diameter: diameter), cornerRadius: diameter / 2,
                contentSuppliesProjection: true
            )
            .plozzCircularFocusStyle()
            .accessibilityLabel(Text("Photo from \(candidate.detailLabel)"))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

            VStack(spacing: 2) {
                Text(candidate.providerLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Text(candidate.detailLabel)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
    }

    // MARK: Section headers

    private func sectionHeader(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .textCase(.uppercase)
            .font(.subheadline.weight(.bold))
            .tracking(1.8)
            .foregroundStyle(palette.secondaryText)
    }

    private func categoryHeader(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.secondaryText)
    }

    #endif

    private func loadPhotoCandidates() async {
        let plexAccounts = photoSourceAccounts.filter { $0.server.provider == .plex }
        var plexHomeUsersByAccount: [String: [PlexHomeUser]] = [:]
        await withTaskGroup(of: (String, [PlexHomeUser]).self) { group in
            for account in plexAccounts {
                let id = account.id
                let fetcher = plexHomeUsersFetcher
                group.addTask { (id, await fetcher(id)) }
            }
            for await (id, users) in group {
                plexHomeUsersByAccount[id] = users
            }
        }
        let candidates = ProfilePhotoCandidate.make(
            accounts: photoSourceAccounts,
            plexHomeUsersByAccount: plexHomeUsersByAccount
        )
        guard !Task.isCancelled else { return }
        photoCandidates = candidates
    }

    private func save() {
        // Saving a cosmetic edit must carry forward account membership and Plex Home
        // mappings even though the editor does not expose them.
        onSave(currentDraft)
    }
}

private struct ProfileNameField: View {
    @Binding var name: String

    var body: some View {
        #if os(tvOS)
        field
        #else
        SettingsSectionGroup {
            field
        }
        #endif
    }

    private var field: some View {
        TextField("Profile name", text: $name)
            .textContentType(.name)
            .autocorrectionDisabled()
            .accessibilityLabel(Text("Profile name"))
            .accessibilityIdentifier("profile-name-input").settingsSearchAnchor("profile-name")
    }
}

#if os(iOS)

// MARK: - iOS touch layout
extension ProfileEditorView {
    var iOSBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                IOSProfilePreviewSection(
                    profileID: editingProfile?.id ?? "preview",
                    profileName: trimmedName,
                    displayName: previewName,
                    subtitle: previewSubtitle,
                    avatarSymbol: avatarSymbol,
                    colorIndex: colorIndex,
                    avatarImageURL: effectiveImageURL,
                    avatarEmoji: effectiveEmoji,
                    avatarEmojiColorIndex: effectiveEmojiColorIndex
                )
                IOSProfileNameSection(name: $name)
                IOSProfileAvatarSection(
                    avatarMode: avatarSelection($avatarMode),
                    avatarSymbol: avatarSelection($avatarSymbol),
                    colorIndex: colorIndex,
                    avatarEmoji: avatarSelection($avatarEmoji),
                    photo: avatarSelection($photo),
                    photoCandidates: photoCandidates,
                    osMajorVersion: osVersion.majorVersion,
                    osMinorVersion: osVersion.minorVersion
                )
                if colorApplies {
                    IOSProfileColorSection(
                        avatarMode: avatarMode,
                        colorIndex: $colorIndex,
                        emojiColorIndex: $emojiColorIndex
                    )
                }
                if isEditing, canDelete, onDelete != nil {
                    IOSProfileDeleteSection(showConfirmation: $showDeleteConfirmation)
                }
            }
            .padding(20)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background { AppBackground(palette: palette).ignoresSafeArea() }
        .scrollContentBackground(.hidden)
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .navigationTitle(isEditing ? "Edit Profile" : "New Profile")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: photoSourceAccounts) { await loadPhotoCandidates() }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(cancelTitle, systemImage: "xmark", action: attemptCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(saveTitle, action: save)
                    .disabled(!canSave)
            }
        }
        .alert("Discard changes?", isPresented: $showDiscardConfirmation) {
            Button("Discard", role: .destructive, action: onCancel)
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("You've made changes that haven't been saved. Going back now will lose them.")
        }
        .alert("Delete this profile?", isPresented: $showDeleteConfirmation) {
            Button("Delete Profile", role: .destructive) { onDelete?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deleting removes this profile's preferences (theme, subtitles, spoilers, Trakt) and which servers it includes. Signed-in server accounts stay in the household pool.")
        }
    }
}

fileprivate struct IOSProfilePreviewSection: View {
    let profileID: String
    let profileName: String
    let displayName: Text
    let subtitle: LocalizedStringResource
    let avatarSymbol: String
    let colorIndex: Int
    let avatarImageURL: String?
    let avatarEmoji: String?
    let avatarEmojiColorIndex: Int?

    @Environment(\.themePalette) private var palette

    var body: some View {
        let profile = Profile(
            id: profileID,
            name: profileName,
            avatarSymbol: avatarSymbol,
            colorIndex: colorIndex,
            avatarImageURL: avatarImageURL,
            avatarEmoji: avatarEmoji,
            avatarEmojiColorIndex: avatarEmojiColorIndex
        )
        VStack(spacing: 12) {
            ProfileAvatarView(profile: profile, size: 104)
                .shadow(color: .black.opacity(0.2), radius: 12, y: 5)
            displayName
                .font(.title2.weight(.bold))
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            Text("Preview")
                + Text(verbatim: ": ")
                + displayName
                + Text(verbatim: ", ")
                + Text(subtitle)
        )
    }
}

fileprivate struct IOSProfileNameSection: View {
    @Binding var name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            IOSProfileSectionHeader(text: "Name")
            ProfileNameField(name: $name)
        }
    }
}

fileprivate struct IOSProfileAvatarSection: View {
    @Binding var avatarMode: ProfileEditorView.AvatarMode
    @Binding var avatarSymbol: String
    let colorIndex: Int
    @Binding var avatarEmoji: String?
    @Binding var photo: EditorPhoto
    let photoCandidates: [ProfilePhotoCandidate]
    let osMajorVersion: Int
    let osMinorVersion: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            IOSProfileSectionHeader(text: "Avatar")
            IOSProfileAvatarModePicker(avatarMode: $avatarMode)
            IOSProfileAvatarPicker(
                avatarMode: avatarMode,
                avatarSymbol: $avatarSymbol,
                colorIndex: colorIndex,
                avatarEmoji: $avatarEmoji,
                photo: $photo,
                photoCandidates: photoCandidates,
                osMajorVersion: osMajorVersion,
                osMinorVersion: osMinorVersion
            )
        }
    }
}

fileprivate struct IOSProfileAvatarModePicker: View {
    @Binding var avatarMode: ProfileEditorView.AvatarMode

    var body: some View {
        Picker("Avatar style", selection: $avatarMode) {
            Text("Emoji").tag(ProfileEditorView.AvatarMode.emoji)
            Text("Photo").tag(ProfileEditorView.AvatarMode.photo)
            Text("Symbol").tag(ProfileEditorView.AvatarMode.symbol)
        }
        .pickerStyle(.segmented)
        .settingsSearchAnchor("profile-avatar-mode", fallbackFor: avatarMode.searchFallbacks)
    }
}

fileprivate struct IOSProfileAvatarPicker: View {
    let avatarMode: ProfileEditorView.AvatarMode
    @Binding var avatarSymbol: String
    let colorIndex: Int
    @Binding var avatarEmoji: String?
    @Binding var photo: EditorPhoto
    let photoCandidates: [ProfilePhotoCandidate]
    let osMajorVersion: Int
    let osMinorVersion: Int

    @State private var showingFullPicker = false
    @State private var rowWidth: CGFloat = 0

    private static let cellDiameter: CGFloat = 60
    private static let cellSpacing: CGFloat = 12

    private var fitCount: Int {
        iOSProfileFitCount(
            width: rowWidth,
            cell: Self.cellDiameter,
            spacing: Self.cellSpacing
        )
    }

    var body: some View {
        Group {
            switch avatarMode {
            case .symbol: symbolRow
            case .emoji: emojiRow
            case .photo: photoRow
            }
        }
        .plozzSheet(isPresented: $showingFullPicker) { fullPickerSheet }
    }

    private var symbolRow: some View {
        HStack(spacing: Self.cellSpacing) {
            IOSProfileMoreCell(systemImage: "square.grid.2x2", label: "Browse all symbols") {
                showingFullPicker = true
            }
            .settingsSearchAnchor("profile-symbol")
            ForEach(fewSymbols, id: \.self) { symbol in
                IOSProfileSymbolTile(
                    symbol: symbol,
                    avatarSymbol: $avatarSymbol,
                    colorIndex: colorIndex
                )
            }
        }
        .iOSProfileMeasureWidth($rowWidth)
    }

    private var emojiRow: some View {
        HStack(spacing: Self.cellSpacing) {
            IOSProfileMoreCell(systemImage: "face.smiling", label: "Browse all emoji") {
                showingFullPicker = true
            }
            .settingsSearchAnchor("profile-emoji")
            ForEach(fewEmoji, id: \.self) { emoji in
                IOSProfileEmojiTile(emoji: emoji, avatarEmoji: $avatarEmoji)
            }
        }
        .iOSProfileMeasureWidth($rowWidth)
    }

    @ViewBuilder
    private var photoRow: some View {
        if photoCandidates.isEmpty {
            IOSProfilePhotoPicker(photoCandidates: [], photo: $photo)
                .settingsSearchAnchor("profile-photo")
        } else {
            HStack(spacing: Self.cellSpacing) {
                IOSProfileMoreCell(systemImage: "photo.on.rectangle", label: "Browse all photos") {
                    showingFullPicker = true
                }
                .settingsSearchAnchor("profile-photo")
                ForEach(fewPhotos) { candidate in
                    IOSProfileCompactPhotoTile(candidate: candidate, photo: $photo)
                }
            }
            .iOSProfileMeasureWidth($rowWidth)
        }
    }

    private var fullPickerSheet: some View {
        IOSProfilePickerSheet(title: sheetTitle) {
            switch avatarMode {
            case .symbol:
                IOSProfileSymbolPicker(avatarSymbol: fullSelection($avatarSymbol), colorIndex: colorIndex)
            case .emoji:
                IOSProfileEmojiPicker(
                    avatarEmoji: fullSelection($avatarEmoji),
                    osMajorVersion: osMajorVersion,
                    osMinorVersion: osMinorVersion
                )
            case .photo:
                IOSProfilePhotoPicker(photoCandidates: photoCandidates, photo: fullSelection($photo))
            }
        }
    }

    private func fullSelection<Value>(_ selection: Binding<Value>) -> Binding<Value> {
        Binding(get: { selection.wrappedValue }, set: { value in
            selection.wrappedValue = value
            showingFullPicker = false
        })
    }

    private var sheetTitle: LocalizedStringResource {
        switch avatarMode {
        case .symbol: ProfileAvatarCopy.symbols
        case .emoji: ProfileAvatarCopy.emoji
        case .photo: ProfileAvatarCopy.photos
        }
    }

    private var fewSymbols: [String] {
        iOSProfileFew(current: avatarSymbol, from: Profile.defaultAvatarSymbols, count: fitCount - 1)
    }

    private var fewEmoji: [String] {
        let all = Profile.avatarEmojiCategories
            .flatMap { $0.availableEmojis(osMajor: osMajorVersion, osMinor: osMinorVersion) }
            .map(\.value)
        return iOSProfileFew(current: avatarEmoji, from: all, count: fitCount - 1)
    }

    private var fewPhotos: [ProfilePhotoCandidate] {
        var ordered: [ProfilePhotoCandidate] = []
        if let match = photoCandidates.first(where: photo.matches) {
            ordered.append(match)
        }
        for candidate in photoCandidates where !ordered.contains(where: { $0.id == candidate.id }) {
            ordered.append(candidate)
        }
        return Array(ordered.prefix(max(fitCount - 1, 1)))
    }
}

fileprivate struct IOSProfileSymbolPicker: View {
    @Binding var avatarSymbol: String
    let colorIndex: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Profile.avatarSymbolCategories) { category in
                VStack(alignment: .leading, spacing: 10) {
                    IOSProfileCategoryHeader(text: category.title)
                    IOSProfileCategoryGrid(items: category.symbols) { symbol in
                        IOSProfileSymbolTile(
                            symbol: symbol,
                            avatarSymbol: $avatarSymbol,
                            colorIndex: colorIndex
                        )
                    }
                }
            }
        }
    }
}

fileprivate struct IOSProfileSymbolTile: View {
    let symbol: String
    @Binding var avatarSymbol: String
    let colorIndex: Int

    @Environment(\.themePalette) private var palette

    var body: some View {
        let isSelected = symbol == avatarSymbol
        let diameter: CGFloat = 60
        Button {
            avatarSymbol = symbol
        } label: {
            ZStack {
                Circle().fill(isSelected
                    ? AnyShapeStyle(ProfileTileColor.color(forIndex: colorIndex))
                    : AnyShapeStyle(palette.cardSurface))
                Image(systemName: symbol)
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(isSelected
                        ? ProfileTileColor.legibleForeground(forIndex: colorIndex)
                        : palette.primaryText)
            }
            .frame(width: diameter, height: diameter)
            .overlay(IOSProfileSelectionRing(isSelected: isSelected))
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(iOSProfileSymbolAccessibilityName(symbol)))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

fileprivate struct IOSProfileEmojiPicker: View {
    @Binding var avatarEmoji: String?
    let osMajorVersion: Int
    let osMinorVersion: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Profile.avatarEmojiCategories) { category in
                let available = category.availableEmojis(
                    osMajor: osMajorVersion,
                    osMinor: osMinorVersion
                ).map(\.value)
                if !available.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        IOSProfileCategoryHeader(text: category.title)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(available, id: \.self) { emoji in
                                    IOSProfileEmojiTile(
                                        emoji: emoji,
                                        avatarEmoji: $avatarEmoji
                                    )
                                }
                            }
                            .padding(.horizontal, 2)
                        }
                    }
                }
            }
        }
    }
}

fileprivate struct IOSProfileEmojiTile: View {
    let emoji: String
    @Binding var avatarEmoji: String?

    @Environment(\.themePalette) private var palette

    var body: some View {
        let isSelected = emoji == avatarEmoji
        let diameter: CGFloat = 60
        Button {
            avatarEmoji = emoji
        } label: {
            ZStack {
                Circle().fill(palette.cardSurface)
                Text(emoji).font(.system(size: 30))
            }
            .frame(width: diameter, height: diameter)
            .overlay(IOSProfileSelectionRing(isSelected: isSelected))
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Emoji \(emoji)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

fileprivate struct IOSProfilePhotoPicker: View {
    let photoCandidates: [ProfilePhotoCandidate]
    @Binding var photo: EditorPhoto

    @Environment(\.themePalette) private var palette

    @ViewBuilder
    var body: some View {
        if photoCandidates.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("No photos to borrow yet", systemImage: "photo.on.rectangle")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
            }
            .padding(.vertical, 8)
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 96, maximum: 132), spacing: 18)],
                spacing: 18
            ) {
                ForEach(photoCandidates) { candidate in
                    IOSProfilePhotoTile(
                        candidate: candidate,
                        photo: $photo
                    )
                }
            }
        }
    }
}

fileprivate struct IOSProfilePhotoTile: View {
    let candidate: ProfilePhotoCandidate
    @Binding var photo: EditorPhoto

    @Environment(\.themePalette) private var palette

    var body: some View {
        let isSelected = photo.matches(candidate)
        let diameter: CGFloat = 88
        VStack(spacing: 8) {
            Button {
                photo = EditorPhoto(candidate)
            } label: {
                ZStack {
                    Circle().fill(palette.cardSurface)
                    FallbackAsyncImage(urls: [candidate.imageURL], variant: .musicThumbnail) {
                        Image(systemName: "person.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())
                }
                .frame(width: diameter, height: diameter)
                .overlay(IOSProfileSelectionRing(isSelected: isSelected))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Photo from \(candidate.detailLabel)"))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

            VStack(spacing: 1) {
                Text(candidate.providerLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Text(candidate.detailLabel)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
    }
}

fileprivate struct IOSProfileColorSection: View {
    let avatarMode: ProfileEditorView.AvatarMode
    @Binding var colorIndex: Int
    @Binding var emojiColorIndex: Int?

    @State private var showingAllColors = false
    @State private var rowWidth: CGFloat = 0

    private static let cellDiameter: CGFloat = 52
    private static let cellSpacing: CGFloat = 12

    private let columns = [GridItem(.adaptive(minimum: 44, maximum: 56), spacing: 12)]

    private var fitCount: Int {
        iOSProfileFitCount(
            width: rowWidth,
            cell: Self.cellDiameter,
            spacing: Self.cellSpacing
        )
    }

    var body: some View {
        let emojiMode = avatarMode == .emoji
        VStack(alignment: .leading, spacing: 12) {
            IOSProfileSectionHeader(text: "Color")
            HStack(spacing: Self.cellSpacing) {
                IOSProfileMoreCell(systemImage: "paintpalette", label: "More colors") {
                    showingAllColors = true
                }
                .settingsSearchAnchor("profile-color")
                if emojiMode {
                    IOSProfileNeutralSwatch(emojiColorIndex: $emojiColorIndex)
                        .settingsSearchAnchor("profile-neutral-emoji")
                }
                ForEach(fewColorIndices(emojiMode: emojiMode), id: \.self) { index in
                    IOSProfileColorSwatch(
                        index: index,
                        emojiMode: emojiMode,
                        colorIndex: $colorIndex,
                        emojiColorIndex: $emojiColorIndex
                    )
                }
            }
            .iOSProfileMeasureWidth($rowWidth)
        }
        .plozzSheet(isPresented: $showingAllColors) {
            IOSProfilePickerSheet(title: "Color") {
                LazyVGrid(columns: columns, spacing: 12) {
                    if emojiMode {
                        IOSProfileNeutralSwatch(emojiColorIndex: $emojiColorIndex)
                    }
                    ForEach(0..<ProfileTileColor.palette.count, id: \.self) { index in
                        IOSProfileColorSwatch(
                            index: index,
                            emojiMode: emojiMode,
                            colorIndex: $colorIndex,
                            emojiColorIndex: $emojiColorIndex
                        )
                    }
                }
            }
            .onChange(of: colorIndex) { _, _ in showingAllColors = false }
            .onChange(of: emojiColorIndex) { _, _ in showingAllColors = false }
        }
    }

    private func fewColorIndices(emojiMode: Bool) -> [Int] {
        let current = emojiMode ? emojiColorIndex : colorIndex
        let count = fitCount - (emojiMode ? 2 : 1)
        return iOSProfileFew(
            current: current,
            from: Array(0..<ProfileTileColor.palette.count),
            count: max(count, 1)
        )
    }
}

fileprivate struct IOSProfileNeutralSwatch: View {
    @Binding var emojiColorIndex: Int?

    var body: some View {
        ColorSwatchButton(
            title: "Neutral background", color: .gray.opacity(0.35), foreground: .white,
            isSelected: emojiColorIndex == nil, unselectedSymbol: "slash.circle"
        ) {
            emojiColorIndex = nil
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

fileprivate struct IOSProfileColorSwatch: View {
    let index: Int
    let emojiMode: Bool
    @Binding var colorIndex: Int
    @Binding var emojiColorIndex: Int?

    var body: some View {
        let isSelected = emojiMode ? (emojiColorIndex == index) : (index == colorIndex)
        ColorSwatchButton(
            title: ProfileTileColor.accessibilityName(forIndex: index),
            color: ProfileTileColor.color(forIndex: index),
            foreground: ProfileTileColor.legibleForeground(forIndex: index),
            isSelected: isSelected
        ) {
            if emojiMode { emojiColorIndex = index } else { colorIndex = index }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

fileprivate struct IOSProfileMoreCell: View {
    let systemImage: String
    let label: LocalizedStringResource
    let action: () -> Void

    @Environment(\.themePalette) private var palette

    var body: some View {
        let diameter: CGFloat = 60
        Button(action: action) {
            ZStack {
                Circle().fill(palette.accent.opacity(0.18))
                Image(systemName: systemImage)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
            .frame(width: diameter, height: diameter)
            .overlay {
                Circle().strokeBorder(
                    palette.accent.opacity(0.55),
                    style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                )
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

fileprivate struct IOSProfileCompactPhotoTile: View {
    let candidate: ProfilePhotoCandidate
    @Binding var photo: EditorPhoto

    @Environment(\.themePalette) private var palette

    var body: some View {
        let isSelected = photo.matches(candidate)
        let diameter: CGFloat = 60
        Button {
            photo = EditorPhoto(candidate)
        } label: {
            ZStack {
                Circle().fill(palette.cardSurface)
                FallbackAsyncImage(urls: [candidate.imageURL], variant: .musicThumbnail) {
                    Image(systemName: "person.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
            }
            .frame(width: diameter, height: diameter)
            .overlay(IOSProfileSelectionRing(isSelected: isSelected))
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Photo from \(candidate.detailLabel)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

fileprivate struct IOSProfilePickerSheet<Content: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder var content: Content

    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background { AppBackground(palette: palette).ignoresSafeArea() }
            .scrollContentBackground(.hidden)
            .environment(\.colorScheme, palette.isLight ? .light : .dark)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

fileprivate func iOSProfileFew<T: Hashable>(current: T?, from list: [T], count: Int) -> [T] {
    guard count > 0 else { return [] }
    var ordered: [T] = []
    if let current { ordered.append(current) }
    for item in list where !ordered.contains(item) {
        ordered.append(item)
    }
    return Array(ordered.prefix(count))
}

fileprivate func iOSProfileFitCount(
    width: CGFloat,
    cell: CGFloat,
    spacing: CGFloat,
    fallback: Int = 5,
    maxCount: Int = 12
) -> Int {
    guard width > 0 else { return fallback }
    let n = Int((width + spacing) / (cell + spacing))
    return min(maxCount, max(3, n))
}

fileprivate struct IOSProfileCategoryGrid<Item: Hashable, Cell: View>: View {
    let items: [Item]
    @ViewBuilder let cell: (Item) -> Cell

    @State private var width: CGFloat = 0

    private let cellSize: CGFloat = 60
    private let minGap: CGFloat = 14
    private let rowSpacing: CGFloat = 16

    var body: some View {
        let count = columnCount(for: width)
        let rows = stride(from: 0, to: items.count, by: count).map { start in
            Array(items[start..<min(start + count, items.count)])
        }
        VStack(spacing: rowSpacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                row.count == count ? AnyView(fullRow(row)) : AnyView(partialRow(row))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .iOSProfileMeasureWidth($width)
    }

    private func fullRow(_ row: [Item]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(row.enumerated()), id: \.offset) { index, item in
                if index > 0 { Spacer(minLength: minGap) }
                cell(item).frame(width: cellSize)
            }
        }
    }

    private func partialRow(_ row: [Item]) -> some View {
        HStack(spacing: minGap) {
            ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                cell(item).frame(width: cellSize)
            }
            Spacer(minLength: 0)
        }
    }

    private func columnCount(for width: CGFloat) -> Int {
        guard width > 0 else { return 4 }
        let fit = max(1, Int((width + minGap) / (cellSize + minGap)))
        for divisor in [8, 4, 2] where divisor <= fit { return divisor }
        return 1
    }
}

fileprivate extension View {
    func iOSProfileMeasureWidth(_ width: Binding<CGFloat>) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { width.wrappedValue = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, newValue in
                        width.wrappedValue = newValue
                    }
            }
        }
    }
}

fileprivate struct IOSProfileDeleteSection: View {
    @Binding var showConfirmation: Bool

    var body: some View {
        Button(role: .destructive) {
            showConfirmation = true
        } label: {
            Label("Delete Profile", systemImage: "trash")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .padding(.top, 8)
    }
}

fileprivate struct IOSProfileSelectionRing: View {
    let isSelected: Bool

    @Environment(\.themePalette) private var palette

    var body: some View {
        Circle().strokeBorder(
            isSelected ? palette.accent : palette.cardBorder,
            lineWidth: isSelected ? 3 : 1
        )
    }
}

fileprivate struct IOSProfileSectionHeader: View {
    let text: LocalizedStringResource

    @Environment(\.themePalette) private var palette

    var body: some View {
        Text(text)
            .textCase(.uppercase)
            .font(.subheadline.weight(.bold))
            .tracking(1.4)
            .foregroundStyle(palette.secondaryText)
    }
}

fileprivate struct IOSProfileCategoryHeader: View {
    let text: LocalizedStringResource

    @Environment(\.themePalette) private var palette

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.secondaryText)
    }
}

fileprivate func iOSProfileSymbolAccessibilityName(_ symbol: String) -> String {   // l10n:content — derived from the SF Symbol identifier
    symbol
        .replacingOccurrences(of: ".fill", with: "")
        .replacingOccurrences(of: ".inverse", with: "")
        .replacingOccurrences(of: "holdinghands", with: "holding hands")
        .replacingOccurrences(of: "gamecontroller", with: "game controller")
        .replacingOccurrences(of: "soccerball", with: "soccer ball")
        .replacingOccurrences(of: "puzzlepiece", with: "puzzle piece")
        .replacingOccurrences(of: "paintpalette", with: "paint palette")
        .replacingOccurrences(of: "pawprint", with: "paw print")
        .replacingOccurrences(of: ".", with: " ")
        .localizedCapitalized
}

#endif

#endif
