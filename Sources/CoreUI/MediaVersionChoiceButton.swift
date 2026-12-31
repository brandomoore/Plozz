#if canImport(SwiftUI)
import CoreModels
import SharedRendering
import SwiftUI

private struct VersionPickerAudioLanguageKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

public extension EnvironmentValues {
    @Entry var useServerVersionFormatting = false

    var versionPickerAudioLanguage: String? {
        get { self[VersionPickerAudioLanguageKey.self] }
        set { self[VersionPickerAudioLanguageKey.self] = newValue }
    }
}

public struct MediaVersionChoiceButton: View {
    private let presentation: MediaVersion.PickerPresentation
    private let isSelected: Bool
    private let isFocused: Bool
    private let action: () -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.versionPickerAudioLanguage) private var preferredAudioLanguage
    @Environment(\.useServerVersionFormatting) private var useServerFormatting
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        presentation: MediaVersion.PickerPresentation,
        isSelected: Bool = false,
        isFocused: Bool = false,
        action: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            label
                #if os(iOS)
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                #else
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
                #if os(tvOS)
                .environment(\.themePalette, isFocused ? .light : palette)
                .environment(\.colorScheme, isFocused ? .light : colorScheme)
                #endif
                #endif
        }
        #if os(iOS)
        .buttonStyle(.plain)
        #else
        .buttonBorderShape(.roundedRectangle(radius: 16))
        .plozzActionButton(role: .secondary)
        #endif
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var label: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                if useServerFormatting, let description = presentation.serverDescription {
                    Text(verbatim: description)
                        .font(.callout)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    standardLabel
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(iOS)
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? palette.accent : palette.tertiaryText)
                .accessibilityHidden(true)
            #else
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
            }
            #endif
        }
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private var standardLabel: some View {
        if let summary = presentation.summaryWithoutBadges {
            Text(verbatim: summary)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        } else if presentation.badges.isEmpty {
            Text("Original")
        }
        if let releaseName = presentation.releaseName {
            releaseLabel(releaseName)
                .accessibilityLabel(Text(verbatim: releaseName))
        }
        if !presentation.badges.isEmpty {
            versionBadges(languages: presentation.prioritizedAudioLanguages(
                preferredLanguage: preferredAudioLanguage ?? LanguageMatch.deviceLanguageCode, locale: locale
            ))
            #if os(tvOS)
            .environment(\.mediaBadgeScale, 1.7)
            #else
            .environment(\.mediaBadgeScale, 0.85)
            #endif
        }
    }

    @ViewBuilder
    private func releaseLabel(_ name: String) -> some View {
        #if os(tvOS)
        if reduceMotion {
            Text(verbatim: MediaSourceDisplayName.wrappingFileName(name))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            PlozzMarqueeText(
                text: Text(verbatim: name.components(separatedBy: .newlines).joined(separator: " ")),
                font: .caption2, color: (isFocused ? ThemePalette.light : palette).secondaryText, inset: 0, fadeWidth: 16,
                isFocused: isFocused, playerTiming: true
            )
        }
        #elseif os(iOS)
        Text(verbatim: MediaSourceDisplayName.wrappingFileName(name))
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
        #else
        ScrollView(.horizontal) {
            Text(verbatim: name).lineLimit(1).fixedSize()
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollIndicators(.hidden)
        .font(.caption2)
        .foregroundStyle(.secondary)
        #endif
    }

    @ViewBuilder
    private func versionBadges(languages: [String]) -> some View {
        if languages.count == 2 {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: badgeSpacing) {
                    formatBadges
                    languageBadge("\(languages[0]) | +1", languages: languages)
                }
                .fixedSize(horizontal: true, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    WrappingHStackLayout(spacing: badgeSpacing, lineSpacing: 6) { formatBadges }
                    ViewThatFits(in: .horizontal) {
                        languageBadge(languages.joined(separator: " | "), languages: languages)
                            .fixedSize(horizontal: true, vertical: true)
                        WrappingHStackLayout(spacing: badgeSpacing, lineSpacing: 6) {
                            ForEach(languages, id: \.self) { language in
                                languageBadge(language, languages: [language])
                            }
                        }
                    }
                }
            }
        } else {
            WrappingHStackLayout(spacing: badgeSpacing, lineSpacing: 6) {
                formatBadges
                if let language = languages.first {
                    languageBadge(
                        languages.count > 1 ? "\(language) | +\(languages.count - 1)" : language,
                        languages: languages
                    )
                }
            }
        }
    }

    private var badgeSpacing: CGFloat {
        #if os(tvOS)
        MetadataBadgeSpacing.betweenBadges
        #else
        8
        #endif
    }

    private var formatBadges: some View {
        ForEach(presentation.formatBadges) { badge in
            versionBadge(badge)
                .environment(\.versionBadgeColors, true)
        }
    }

    private func versionBadge(_ badge: MediaBadge) -> some View {
        MetadataMediaBadgeChip(badge: badge, adjacentSpacing: badgeSpacing)
    }

    private func languageBadge(_ label: String, languages: [String]) -> some View { // l10n:content - language names already resolved for the current locale.
        versionBadge(MediaBadge(label, style: .audio))
            .accessibilityLabel(Text(verbatim: languages.joined(separator: ", ")))
    }
}

#if os(iOS)
public struct MediaVersionChoiceRows: View {
    let versions: [MediaVersion]
    let selectedVersionID: String?
    let onSelect: (String) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette

    public init(versions: [MediaVersion], selectedVersionID: String?, onSelect: @escaping (String) -> Void) {
        self.versions = versions
        self.selectedVersionID = selectedVersionID
        self.onSelect = onSelect
    }

    public var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(versions) { version in
                MediaVersionChoiceButton(
                    presentation: .init(version, locale: locale),
                    isSelected: version.id == selectedVersionID
                ) {
                    onSelect(version.id)
                }
                .accessibilityIdentifier("version-choice-\(version.id)")
                .overlay(alignment: .bottom) {
                    if version.id != versions.last?.id {
                        Divider().padding(.leading, 16)
                    }
                }
            }
        }
        .background(palette.cardSurface, in: .rect(cornerRadius: 16))
    }
}
#endif

public struct MediaVersionPicker: View {
    private let onClose: (() -> Void)?
    private let versions: [MediaVersion]
    private let selectedVersionID: String?
    private let title: LocalizedStringKey
    private let footer: LocalizedStringKey?
    private let onSelect: (String) -> Void
    private let loadVersions: MediaVersionInventoryLoader?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @FocusState private var focusedID: String?

    public init(
        versions: [MediaVersion],
        selectedVersionID: String?,
        title: LocalizedStringKey = "Version",
        footer: LocalizedStringKey? = nil,
        loadVersions: MediaVersionInventoryLoader? = nil,
        onClose: (() -> Void)? = nil,
        onSelect: @escaping (String) -> Void
    ) {
        self.onClose = onClose
        self.versions = versions
        self.selectedVersionID = selectedVersionID
        self.title = title
        self.footer = footer
        self.onSelect = onSelect
        self.loadVersions = loadVersions
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    MediaVersionInventoryContent(versions: versions, loadVersions: loadVersions) { inventory in
                        #if os(iOS)
                        MediaVersionChoiceRows(versions: inventory, selectedVersionID: selectedVersionID) { id in
                            close()
                            onSelect(id)
                        }
                        #else
                        ForEach(inventory) { version in
                            MediaVersionChoiceButton(
                                presentation: .init(version, locale: locale),
                                isSelected: version.id == selectedVersionID,
                                isFocused: focusedID == version.id
                            ) {
                                close()
                                onSelect(version.id)
                            }
                            .focused($focusedID, equals: version.id)
                            .accessibilityIdentifier("version-choice-\(version.id)")
                        }
                        #if os(tvOS)
                        .onAppear { focusedID = inventory.first?.id }
                        #endif
                        #endif
                    }
                    if let footer {
                        Text(footer)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
            .navigationTitle(versions.contains(where: \.isExternalSource) ? "Sources" : title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { close() }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("version-picker-close")
                }
                #else
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { close() }
                }
                #endif
            }
            #if os(tvOS)
            .defaultFocus($focusedID, versions.first?.id)
            #endif
        }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }
}
#endif
