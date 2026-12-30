#if os(iOS)
import AppRuntime
import CoreModels
import SwiftUI
import UIKit

/// Keep this observer outside navigation stacks. A push would otherwise cancel
/// the capture task before it could acknowledge the request.
struct PlozziOSScreenshotRouter: View {
    let appModel: PlozziOSAppModel

    private var director: PlozziOSScreenshotDirector { appModel.screenshotDirector }
    private var accounts: [ResolvedAccount] { appModel.accountsProviders.resolvedActiveAccounts }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: director.request) { await perform() }
    }

    private func perform() async {
        guard let request = director.request else { return }
        // Clearing the request changes the task identity and cancels an in-flight burst.
        let outcome = await reach(request)
        guard director.request == request else { return }
        director.finish(Task.isCancelled ? PlozziOSScreenshotDirector.Outcome.cancelled.rawValue : outcome)
        director.request = nil
    }

    func reach(_ request: PlozziOSScreenshotDirector.Request) async -> String {
        guard !Task.isCancelled else { return PlozziOSScreenshotDirector.Outcome.cancelled.rawValue }
        switch request {
        case .home:
            guard await popToRoot() else { return notFound }

        case let .detail(title):
            guard let item = await find(title) else { return notFound }
            guard await popToRoot(), let navigate = director.navigateToItem else { return notFound }
            let checkpoint = director.arrivalCheckpoint()
            navigate(item)
            return await director.awaitArrival(after: checkpoint).rawValue

        case let .person(title, name):
            guard let item = await find(title) else { return notFound }
            // Read credits directly so the person page can open without mounting an item detail page.
            guard let person = await person(named: name, in: item) else { return notFound }
            guard await popToRoot(), let navigate = director.navigateToPerson else { return notFound }
            let checkpoint = director.arrivalCheckpoint()
            navigate(person, item.sourceAccountID)
            return await director.awaitArrival(after: checkpoint).rawValue

        case let .library(name):
            guard let route = await library(named: name) else { return notFound }
            guard await popToRoot(), let navigate = director.navigateToLibrary else { return notFound }
            let checkpoint = director.arrivalCheckpoint()
            navigate(route)
            return await director.awaitArrival(after: checkpoint).rawValue

        case let .play(title, seconds, pause):
            guard let item = await find(title) else { return notFound }
            guard await popToRoot(), let play = director.startPlayback else { return notFound }
            PlozziOSScreenshotSeed.pausesPlayback = pause
            PlozziOSScreenshotSeed.pendingPlayerSeek = pause ? seconds : nil
            play(item, seconds)

        case let .burstFirst(index, frames, fps):
            guard let item = director.detailItemAt?(index)
                    ?? (index == 0 ? director.firstDetailItem?() : nil)
                    ?? (index == 0 ? director.firstHomeItem?() : nil)
            else { return notFound }
            guard await popToRoot(), let navigate = director.navigateToItem else { return notFound }
            return await director.captureDetailEntryBurst(
                item: item, frames: frames, fps: fps
            ) {
                navigate(item)
            }

        case let .burst(title, frames, fps):
            guard let item = await find(title) else { return notFound }
            guard await popToRoot(), let navigate = director.navigateToItem else { return notFound }
            return await director.captureDetailEntryBurst(
                item: item, frames: frames, fps: fps
            ) {
                navigate(item)
            }

        case let .rotate(landscape):
            await rotate(landscape: landscape)

        case let .probe(title):
            var found: [String] = []
            for resolved in accounts {
                guard let results = try? await resolved.provider.search(query: title, limit: 25)
                else { continue }
                found.append(contentsOf: results.map { "\($0.title) [\($0.kind.rawValue)]" })
            }
            return found.isEmpty ? notFound : found.joined(separator: "\n")
        }
        return PlozziOSScreenshotDirector.Outcome.ok.rawValue
    }

    private var notFound: String { PlozziOSScreenshotDirector.Outcome.notFound.rawValue }

    /// Request rotation in the app so the capture host does not need a UI test runner.
    @MainActor
    private func rotate(landscape: Bool) async {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            scene.requestGeometryUpdate(
                .iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait)
            )
        }
        // The host captures on acknowledgment, after the rotation animation.
        try? await Task.sleep(for: .milliseconds(1200))
        #endif
    }

    /// SwiftUI can coalesce a pop and a push in one update. Let the reset land first.
    private func popToRoot() async -> Bool {
        guard !Task.isCancelled, let selectHome = director.selectHomeTab,
              let dismiss = director.dismissPlayback, let reset = director.resetNavigation else { return false }
        selectHome()
        dismiss()
        reset()
        await settlePush()
        return !Task.isCancelled
    }

    private func settlePush() async {
        try? await Task.sleep(for: .milliseconds(700))
    }

    /// Some catalogs reject full titles. Broaden the query but prefer an exact title
    /// across all accounts before accepting a fallback.
    private func find(_ title: String) async -> MediaItem? {  // l10n:content — a media title from the server
        var fallback: MediaItem?
        for query in Self.queries(for: title) {
            for resolved in accounts {
                guard let results = try? await resolved.provider.search(query: query, limit: 40),
                      !results.isEmpty
                else { continue }
                let tagged = results.map { $0.taggingSource(resolved.account.id) }
                if let exact = tagged.first(where: {
                    $0.title.compare(title, options: .caseInsensitive) == .orderedSame
                }) {
                    return exact
                }
                fallback = fallback ?? tagged.first
            }
        }
        return fallback
    }

    private static func queries(for title: String) -> [String] {  // l10n:content — a media title from the server
        let words = title.split(separator: " ").map(String.init)
        guard words.count > 1 else { return [title] }
        var seen = Set<String>()
        return (1...words.count)
            .reversed()
            .map { words.prefix($0).joined(separator: " ") }
            // A shortened title can end at punctuation the catalog treats literally.
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " :-,.")) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func person(named name: String, in item: MediaItem) async -> MediaPerson? {
        let detailed = (try? await appModel.provider(for: item)?.item(id: item.id)) ?? item
        let cast = detailed.cast.isEmpty ? detailed.people : detailed.cast
        return cast.first {
            $0.name.compare(name, options: .caseInsensitive) == .orderedSame
        } ?? cast.first { $0.name.localizedCaseInsensitiveContains(name) }
    }

    private func library(named name: String?) async -> PlozziOSLibraryRoute? {
        for resolved in accounts {
            guard let libraries = try? await resolved.provider.libraries(),
                  !libraries.isEmpty
            else { continue }
            guard let name else {
                return PlozziOSLibraryRoute(library: libraries[0], accountID: resolved.account.id)
            }
            if let match = libraries.first(where: {
                $0.title.localizedCaseInsensitiveContains(name)
            }) {
                return PlozziOSLibraryRoute(library: match, accountID: resolved.account.id)
            }
        }
        return nil
    }
}
#endif
