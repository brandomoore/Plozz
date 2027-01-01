#if canImport(SwiftUI)
import CoreModels
import CoreUI
import Observation
import SwiftUI

public struct LiveTVXtreamSource: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public static func sources(
        in accounts: [Account], names: [String: String]?, mode: (String) throws -> IPTVCredential.Mode
    ) -> [Self] {
        accounts.compactMap { account in
            guard account.server.provider == .iptv, (try? mode(account.id)) == .xtream else { return nil }
            return Self(id: account.id, name: names?[account.id] ?? account.server.name)
        }
    }
}

@MainActor
@Observable
public final class LiveTVSettingsSources {
    @ObservationIgnored private let makeContent: (AnyView) -> AnyView
    @ObservationIgnored private let loadXtreamSources: () -> [LiveTVXtreamSource]

    public init(
        xtreamSources: @escaping () -> [LiveTVXtreamSource] = { [] }, content: @escaping (AnyView) -> AnyView
    ) {
        loadXtreamSources = xtreamSources
        makeContent = content
    }

    public var xtreamSources: [LiveTVXtreamSource] { loadXtreamSources() }
    public func content(preferences: AnyView) -> AnyView { makeContent(preferences) }
}

struct XtreamLiveFormatRow: View {
    let sourceID: String
    let preference: XtreamLiveFormatPreference
    let isAvailable: () -> Bool
    var isSearchAnchor = true
    @State private var format = XtreamLiveFormat.transportStream
    @State private var saveFailed = false

    var body: some View {
        SettingsMenuRow(title: "Live stream format", value: Text(verbatim: format.label)) {
            Picker("Live stream format", selection: Binding(get: { format }, set: save)) {
                ForEach(XtreamLiveFormat.allCases, id: \.self) { Text(verbatim: $0.label).tag($0) }
            }
        }
        .accessibilityIdentifier("live-tv-stream-format")
        .settingsSearchAnchor(isSearchAnchor ? "live-stream-format" : "live-stream-format-\(sourceID)")
        .onAppear { format = (try? preference.load()) ?? .transportStream }
        if saveFailed {
            InlineErrorMessage(Text("Couldn’t update this source. Reopen Sources and try again."))
        }
    }

    private func save(_ value: XtreamLiveFormat) {
        do {
            guard isAvailable() else { throw AppError.unauthorized }
            try preference.save(value)
            format = value
            saveFailed = false
        } catch { saveFailed = true }
    }
}
#endif
