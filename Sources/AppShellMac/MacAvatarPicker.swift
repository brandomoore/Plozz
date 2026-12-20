#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacAvatarGrid: View {
    let profile: Profile
    let emoji: Bool
    @Binding var selection: MacAvatarChoice?
    private static let version = ProcessInfo.processInfo.operatingSystemVersion
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 8)
    @State private var categoryID: String?

    private struct Category: Identifiable {
        let id: String
        let title: LocalizedStringResource
        let items: [String]
    }

    private static let emojis = Profile.avatarEmojiCategories.map {
        Category(id: $0.id, title: $0.title, items: $0.availableEmojis(
            osMajor: version.majorVersion, osMinor: version.minorVersion
        ).map(\.value))
    }.filter { !$0.items.isEmpty }
    private static let symbols = Profile.avatarSymbolCategories.map {
        Category(id: $0.id, title: $0.title, items: $0.symbols.filter {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
        })
    }.filter { !$0.items.isEmpty }

    var body: some View {
        let categories = emoji ? Self.emojis : Self.symbols
        let current = emoji ? profile.avatarEmoji : profile.avatarEmoji == nil ? profile.avatarSymbol : nil
        let selected = categories.first { $0.id == categoryID } ??
            categories.first { $0.items.contains(current ?? "") } ?? categories.first
        if let selected {
            Picker("Category", selection: Binding(get: { selected.id }, set: { categoryID = $0 })) {
                ForEach(categories) { Text($0.title).tag($0.id) }
            }.labelsHidden().fixedSize()
            ScrollView {
                LazyVGrid(columns: Self.columns, spacing: 6) {
                    ForEach(selected.items, id: \.self) { value in
                        cell(value, selected: current == value) {
                            if emoji {
                                selection = .emoji(value, color: profile.avatarEmojiColorIndex)
                            } else {
                                selection = .symbol(value, color: profile.colorIndex)
                            }
                        }
                    }
                }.padding(4)
            }.id(selected.id)
        }
    }

    private func cell(_ value: String, selected: Bool, action: @escaping () -> Void) -> some View {
        let active = selected && profile.avatarImageURL == nil && profile.avatarPhotoSource == nil
        return Button(action: action) {
            ZStack {
                if emoji {
                    Text(verbatim: value).font(.system(size: 24))
                } else {
                    Image(systemName: value).font(.system(size: 18, weight: .medium))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(.primary.opacity(active ? 0.17 : 0.05), in: CardGeometry.content)
            .overlay(alignment: .bottomTrailing) {
                if active { Image(systemName: "checkmark.circle.fill").font(.caption).background(.background, in: .circle) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct MacAvatarColors: View {
    let profile: Profile
    @Binding var selection: MacAvatarChoice?

    var body: some View {
        let index = profile.avatarEmoji == nil ? profile.clampedColorIndex : profile.avatarEmojiColorIndex
        HStack(spacing: 8) {
            if let value = profile.avatarEmoji {
                Button { selection = .emoji(value, color: nil) } label: {
                    Image(systemName: index == nil ? "checkmark.circle.fill" : "circle.slash")
                        .font(.title2).frame(width: 24, height: 24)
                }
                .buttonStyle(.plain).help("Neutral background")
                .accessibilityLabel("Neutral background")
                .accessibilityAddTraits(index == nil ? .isSelected : [])
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 20), spacing: 4) {
                ForEach(ProfileTileColor.palette.indices, id: \.self) { color in
                    Button {
                        if let value = profile.avatarEmoji { selection = .emoji(value, color: color) }
                        else { selection = .symbol(profile.avatarSymbol, color: color) }
                    } label: {
                        Circle().fill(ProfileTileColor.color(forIndex: color))
                            .overlay {
                                if index == color {
                                    Image(systemName: "checkmark").font(.caption.bold())
                                        .foregroundStyle(ProfileTileColor.legibleForeground(forIndex: color))
                                }
                            }
                            .frame(width: 22, height: 22).padding(1).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(Text(ProfileTileColor.accessibilityName(forIndex: color)))
                    .accessibilityLabel(Text(ProfileTileColor.accessibilityName(forIndex: color)))
                    .accessibilityAddTraits(index == color ? .isSelected : [])
                }
            }
        }
    }
}

struct MacAvatarPhotos: View {
    let profile: Profile
    let accounts: [Account]
    @Binding var selection: MacAvatarChoice?
    @Environment(MacSession.self) private var session
    @State private var photos: [MacAvatarPhoto] = []
    @State private var loading = true
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(photos) { photo in
                    let choice = MacAvatarChoice.photo(photo)
                    let active = selectedSource == photo.id
                    Button { selection = choice } label: {
                        HStack {
                            MacProfileAvatar(profile: preview(choice), size: 40)
                            VStack(alignment: .leading) {
                                Text(verbatim: photo.account.userName).font(.headline)
                                Text(verbatim: profile.sourceDisplayName(for: photo.account)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if active { Image(systemName: "checkmark") }
                        }.contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
                if loading { ProgressView().controlSize(.small) }
                else if failed {
                    Text("Some photos couldn’t load.")
                    Button("Retry") { retry += 1 }
                } else if photos.isEmpty { Text("No account photos available.").foregroundStyle(.secondary) }
            }.padding(6)
        }
        .task(id: retry) {
            photos = []
            failed = false
            loading = true
            for account in accounts {
                guard !Task.isCancelled, let owner = session.library?.source(account.id) else { continue }
                do {
                    if let photo = try await MacAvatarPhoto.load(from: owner, session: session, profile: profile) {
                        photos.append(photo)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    failed = true
                }
            }
            loading = false
        }
    }

    private var selectedSource: String? {
        guard let selection else { return profile.avatarPhotoSource?.accountID }
        if case .photo(let photo) = selection { return photo.id }
        return nil
    }

    private func preview(_ choice: MacAvatarChoice) -> Profile {
        var copy = profile
        choice.apply(to: &copy)
        return copy
    }
}
#endif
