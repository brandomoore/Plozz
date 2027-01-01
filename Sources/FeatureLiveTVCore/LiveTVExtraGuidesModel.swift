import CoreModels
import Foundation
import Observation

@MainActor
@Observable
public final class LiveTVExtraGuidesModel {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let url: URL
        public let loadedAt: Date?
        public let channelCount: Int?
        public let couldNotLoad: Bool
        public var id: String { url.absoluteString }

        public var displayAddress: String {
            guard let host = url.host(percentEncoded: false) else { return "" }
            return host + (url.port.map { ":\($0)" } ?? "") + url.path(percentEncoded: false)
        }

        public init(url: URL, loadedAt: Date? = nil, channelCount: Int? = nil, couldNotLoad: Bool = false) {
            self.url = url
            self.loadedAt = loadedAt
            self.channelCount = channelCount
            self.couldNotLoad = couldNotLoad
        }
    }

    public enum MoveDirection: Equatable, Sendable {
        case up, down
    }

    public enum Issue: Equatable, Sendable {
        case invalidAddress, duplicate, tooMany, couldNotSave

        public var message: LocalizedStringResource {
            switch self {
            case .invalidAddress: "Enter a web address starting with http:// or https://."
            case .duplicate: "This guide is already added."
            case .tooMany: "No more guides can be added."
            case .couldNotSave: "The guide couldn't be saved. Please try again."
            }
        }
    }

    public typealias Load = @MainActor (_ accountID: String) -> [Entry]?
    public typealias Save = @MainActor (_ accountID: String, _ urls: [URL]) throws -> Void

    public static let maximumGuides = 31

    public private(set) var issue: Issue?
    private var revision = 0
    @ObservationIgnored private let load: Load
    @ObservationIgnored private let save: Save

    public init(load: @escaping Load, save: @escaping Save) {
        self.load = load
        self.save = save
    }

    public func entries(accountID: String) -> [Entry]? {
        _ = revision
        return load(accountID)
    }

    @discardableResult
    public func add(address: String, accountID: String) -> Bool {
        guard let current = entries(accountID: accountID) else { return false }
        guard let url = LiveTVPlaylistSource.sourceURL(from: address) else { return fail(.invalidAddress) }
        guard !current.contains(where: { $0.url == url }) else { return fail(.duplicate) }
        guard current.count < Self.maximumGuides else { return fail(.tooMany) }
        return commit(current.map(\.url) + [url], accountID: accountID)
    }

    @discardableResult
    public func remove(_ url: URL, accountID: String) -> Bool {
        guard let current = entries(accountID: accountID) else { return false }
        return commit(current.map(\.url).filter { $0 != url }, accountID: accountID)
    }

    @discardableResult
    public func move(_ url: URL, direction: MoveDirection, accountID: String) -> Bool {
        guard let current = entries(accountID: accountID) else { return false }
        let urls = current.map(\.url)
        guard let index = urls.firstIndex(of: url) else { return false }
        let target = direction == .up ? index - 1 : index + 1
        guard urls.indices.contains(target) else { return false }
        var reordered = urls
        reordered.swapAt(index, target)
        return commit(reordered, accountID: accountID)
    }

    @discardableResult
    public func move(fromOffsets source: IndexSet, toOffset destination: Int, accountID: String) -> Bool {
        guard let current = entries(accountID: accountID) else { return false }
        let urls = current.map(\.url)
        guard !source.isEmpty,
              source.allSatisfy({ urls.indices.contains($0) }),
              destination >= 0, destination <= urls.count else { return false }
        let sortedOffsets = source.sorted()
        let moved = sortedOffsets.map { urls[$0] }
        var remaining = urls
        for offset in sortedOffsets.reversed() {
            remaining.remove(at: offset)
        }
        let adjustedDestination = destination - sortedOffsets.filter { $0 < destination }.count
        remaining.insert(contentsOf: moved, at: adjustedDestination)
        if remaining == urls {
            issue = nil
            return true
        }
        return commit(remaining, accountID: accountID)
    }

    @discardableResult
    public func reorder(_ urls: [URL], accountID: String) -> Bool {
        guard let current = entries(accountID: accountID) else { return false }
        let currentURLs = current.map(\.url)
        guard urls.count == currentURLs.count,
              Set(urls).count == urls.count,
              Set(urls) == Set(currentURLs) else { return false }
        if urls == currentURLs {
            issue = nil
            return true
        }
        return commit(urls, accountID: accountID)
    }

    public func clearIssue() { issue = nil }

    public func refresh() { revision += 1 }

    private func commit(_ urls: [URL], accountID: String) -> Bool {
        do {
            try save(accountID, urls)
            issue = nil
            revision += 1
            return true
        } catch {
            return fail(.couldNotSave)
        }
    }

    private func fail(_ issue: Issue) -> Bool {
        self.issue = issue
        return false
    }
}
