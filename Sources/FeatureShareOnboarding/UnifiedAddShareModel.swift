import Foundation
import Observation
import ShareRuntimeCore
import CoreModels
import CoreNetworking
import FeatureAuthCore
import ProviderShare
import MediaTransportHTTP
import MediaTransportWebDAV
import MediaTransportSFTP
import MediaTransportFTP
import MediaTransportNFS

public struct NFSShareConfiguration: Equatable {
    public let host: String
    public let port: Int?
    public let exportPath: String
    public let subpath: String
    public let displayName: String
    public let libraryConfiguration: MediaShareLibraryConfiguration?

    public init(
        host: String,
        port: Int?,
        exportPath: String,
        subpath: String,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        self.host = host
        self.port = port
        self.exportPath = exportPath
        self.subpath = subpath
        self.displayName = displayName
        self.libraryConfiguration = libraryConfiguration
    }
}

public struct SFTPShareConfiguration: Equatable {
    public let host: String
    public let port: Int?
    public let path: String
    public let username: String
    public let password: String
    public let hostKeyPin: SHA256Fingerprint
    public let displayName: String
    public let libraryConfiguration: MediaShareLibraryConfiguration?

    public init(
        host: String,
        port: Int?,
        path: String,
        username: String,
        password: String,
        hostKeyPin: SHA256Fingerprint,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        self.host = host
        self.port = port
        self.path = path
        self.username = username
        self.password = password
        self.hostKeyPin = hostKeyPin
        self.displayName = displayName
        self.libraryConfiguration = libraryConfiguration
    }
}

public struct FTPShareConfiguration: Equatable {
    public let baseURL: URL
    public let auth: MediaShareFTPAuth
    public let trustPin: SHA256Fingerprint?
    public let displayName: String
    public let libraryConfiguration: MediaShareLibraryConfiguration?

    public init(
        baseURL: URL,
        auth: MediaShareFTPAuth,
        trustPin: SHA256Fingerprint?,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        self.baseURL = baseURL
        self.auth = auth
        self.trustPin = trustPin
        self.displayName = displayName
        self.libraryConfiguration = libraryConfiguration
    }
}

public enum MediaShareOnboardingResult: Equatable {
    case nfs(NFSShareConfiguration)
    case sftp(SFTPShareConfiguration)
    case ftp(FTPShareConfiguration)
}


@MainActor
@Observable
public final class UnifiedAddShareModel {

    public enum Step: Equatable {
        case chooseDevice
        case connect
        case verifyTrust(sha256: Data)
        case pickLocation
        case comingSoon(MediaShareTransportKind)
    }

    public enum AuthMode: Equatable { case usernamePassword, token }

    public struct LocationItem: Identifiable, Equatable {
        public let name: String
        public let path: String
        public let isBrowsable: Bool
        public var id: String { path }
    }

    public enum LocationLoad: Equatable {
        case idle, loading, loaded
        case needsAuth, badCredentials, unreachable
        case failed(LocalizedStringResource)
    }

    // MARK: Discovery
    public private(set) var boxes: [DiscoveredMediaShareBox] = []
    public private(set) var scanning = false

    // MARK: Step
    public private(set) var step: Step = .chooseDevice

    // MARK: Connect form
    public var selectedTransport: MediaShareTransportKind = .smb
    public var address = ""
    public var portText = ""
    public var username = ""
    public var password = ""
    public var token = ""
    public var authMode: AuthMode = .usernamePassword
    public private(set) var detecting = false
    public private(set) var connectError: LocalizedStringResource?
    public private(set) var detectedDoors: [DiscoveredMediaShareBox.Door] = []

    // MARK: Location
    public private(set) var locations: [LocationItem] = []
    public private(set) var locationLoad: LocationLoad = .idle
    public private(set) var currentPath = "/" {
        didSet { inferLibraryContentIfUnedited(from: currentPath) }
    }
    public var manualShare = ""
    private struct LibraryDraft: Equatable {
        var name = ""
        var contentType: MediaShareLibraryConfiguration.ContentType = .automatic
        var contentSelectionWasEdited = false
    }
    private var libraryDraft = LibraryDraft()
    public var displayName: String {
        get { libraryDraft.name }
        set { libraryDraft.name = newValue }
    }
    public var libraryContentType: MediaShareLibraryConfiguration.ContentType {
        get { libraryDraft.contentType }
        set {
            libraryDraft.contentType = newValue
            libraryDraft.contentSelectionWasEdited = true
        }
    }

    private var resolvedHost = ""
    private var resolvedPort: Int?
    private var webDAVProbeResult: (host: String, port: Int, scheme: String)?

    var webDAVScheme: String? {
        guard selectedTransport == .webDAV else { return nil }
        if let scheme = explicitScheme(from: address) ?? detectedWebDAVScheme { return scheme }
        guard let result = webDAVProbeResult, result.host == normalizedHost(address),
              result.port == currentPort else { return nil }
        return result.scheme
    }
    private var trust: WebDAVOnboardingTrust = .system
    private var approvedPin: Data?

    public var onSMBConfigured: (ShareDraft) -> Void = { _ in }
    public var onWebDAVConfigured: (WebDAVShareConfiguration) -> Void = { _ in }
    public var onMediaShareConfigured: (MediaShareOnboardingResult) -> Void = { _ in }

    private let discovery: BonjourServiceDiscovery
    private let sweeper: MediaSharePortSweeper
    private let serviceProbe: any MediaShareServiceProbing
    private let smbProbe: any SMBOnboardingProbing
    private let webDAVProbe: any WebDAVOnboardingProbing
    private let sftpProbe: any SFTPOnboardingProbing
    private let ftpProbe: any FTPOnboardingProbing
    private let nfsProbe: any NFSOnboardingProbing
    private var scanTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var detectedHost: String?
    private var fullDoorsByHost: [String: [DiscoveredMediaShareBox.Door]] = [:]

    private struct BrowseContext: Equatable {
        var confirmedPath = "/"
        var selectedSMBShare: String?
        var selectedNFSExport: String?
        var minimumPath = "/"
        var canReturnToRootList = false
    }

    private var browseContext = BrowseContext()
    private(set) var confirmedPath: String {
        get { browseContext.confirmedPath }
        set { browseContext.confirmedPath = newValue }
    }
    private var selectedSMBShare: String? {
        get { browseContext.selectedSMBShare }
        set { browseContext.selectedSMBShare = newValue }
    }
    private var selectedNFSExport: String? {
        get { browseContext.selectedNFSExport }
        set { browseContext.selectedNFSExport = newValue }
    }
    private var minimumBrowsePath: String {
        get { browseContext.minimumPath }
        set { browseContext.minimumPath = newValue }
    }
    private var canReturnToRootList: Bool {
        get { browseContext.canReturnToRootList }
        set { browseContext.canReturnToRootList = newValue }
    }
    private var pendingSFTPHostKey: Data?
    private var approvedHostKeyPin: Data?

    public init(
        smbProbe: any SMBOnboardingProbing = SMBOnboardingProbe(),
        webDAVProbe: any WebDAVOnboardingProbing = WebDAVOnboardingProbe(),
        serviceProbe: any MediaShareServiceProbing = ProtocolServiceProbe(),
        sftpProbe: any SFTPOnboardingProbing = SFTPOnboardingProbe(),
        ftpProbe: any FTPOnboardingProbing = FTPOnboardingProbe(),
        nfsProbe: any NFSOnboardingProbing = NFSOnboardingProbe()
    ) {
        self.smbProbe = smbProbe
        self.webDAVProbe = webDAVProbe
        self.serviceProbe = serviceProbe
        self.sweeper = MediaSharePortSweeper(probe: serviceProbe)
        self.sftpProbe = sftpProbe
        self.ftpProbe = ftpProbe
        self.nfsProbe = nfsProbe
        self.discovery = BonjourServiceDiscovery(mapping: Self.mapping)
    }

    // MARK: - Catalog-derived config

    private static let mapping = BonjourTransportMapping(
        MediaShareTransportCatalog.all.flatMap { descriptor in
            descriptor.bonjourServiceTypes.map { serviceType in
                let scheme: String?
                switch serviceType {
                case "_webdav._tcp": scheme = "http"
                case "_webdavs._tcp": scheme = "https"
                default: scheme = nil
                }
                return (
                    serviceType: serviceType,
                    transport: descriptor.kind,
                    defaultPort: Optional(descriptor.defaultPort),
                    scheme: scheme
                )
            }
        }
    )
    private static let sweepSpecs = MediaShareTransportCatalog.all.map {
        TransportSweepSpec(
            transport: $0.kind,
            targets: $0.sweepTargets,
            defaultPort: $0.defaultPort
        )
    }

    public func descriptor(_ kind: MediaShareTransportKind) -> TransportOnboardingDescriptor? {
        MediaShareTransportCatalog.descriptor(for: kind)
    }

    // MARK: - Discovery

    public func startScan() {
        startScan(services: discovery.discoverMediaShares(timeout: 6))
    }

    func startScan(services: AsyncStream<DiscoveredNetworkService>) {
        scanTask?.cancel()
        boxes = []
        scanning = true
        fullDoorsByHost = [:]
        scanTask = Task {
            await withTaskGroup(of: Void.self) { group in
                var seen = Set<String>()
                var advertised: [DiscoveredNetworkService] = []
                for await service in services {
                    guard !Task.isCancelled else { break }
                    advertised.append(service)
                    recordDoors(host: service.host, [
                        .init(transport: service.transport, port: service.port, scheme: service.scheme)
                    ])
                    boxes = MediaShareBoxGrouping.group(advertised).map { box in
                        box.mergingDoors(fullDoorsByHost[box.id] ?? [])
                    }
                    if seen.insert(service.host.lowercased()).inserted {
                        group.addTask { await self.sweepAndMerge(host: service.host) }
                    }
                }
            }
            if !Task.isCancelled { self.scanning = false }
        }
    }

    private func recordDoors(host: String, _ doors: [DiscoveredMediaShareBox.Door]) {
        let key = host.lowercased()
        var list = fullDoorsByHost[key] ?? []
        for door in doors where !list.contains(door) { list.append(door) }
        fullDoorsByHost[key] = list
    }

    private func sweepAndMerge(host: String) async {
        guard !Task.isCancelled else { return }
        let found = await sweeper.sweep(host: host, specs: Self.sweepSpecs)
        guard !Task.isCancelled, !found.isEmpty,
              let index = boxes.firstIndex(where: { $0.id == host.lowercased() }) else { return }
        recordDoors(host: host, found)
        boxes[index] = boxes[index].mergingDoors(found)
    }

    public func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        scanning = false
    }

    // MARK: - Entering the Connect form

    public func openConnect(for box: DiscoveredMediaShareBox) {
        stopScan()
        resetForm()
        address = ShareProvider.bracketedHostIfIPv6(box.host)
        detectedHost = address
        detectedDoors = fullDoorsByHost[box.host.lowercased()] ?? box.doors
        let best = MediaShareTransportCatalog.preferredKind(among: detectedDoors.map(\.transport)) ?? .smb
        applyTransport(best)
        step = .connect
    }

    public func openManualConnect() {
        stopScan()
        resetForm()
        detectedDoors = []
        applyTransport(.smb)
        step = .connect
    }

    private func resetForm() {
        workTask?.cancel()
        detecting = false
        detectedHost = nil
        pendingWebDAVURL = nil
        webDAVOriginURL = nil
        connectError = nil
        username = ""; password = ""; token = ""; manualShare = ""
        libraryDraft = LibraryDraft()
        address = ""
        portText = ""
        authMode = .usernamePassword
        locations = []; locationLoad = .idle; currentPath = "/"
        webDAVProbeResult = nil
        trust = .system; approvedPin = nil
        confirmedPath = "/"
        selectedSMBShare = nil
        selectedNFSExport = nil
        minimumBrowsePath = "/"
        canReturnToRootList = false
        pendingSFTPHostKey = nil
        approvedHostKeyPin = nil
    }

    public var showsCurrentFolder: Bool {
        switch selectedTransport {
        case .smb:
            return selectedSMBShare != nil
        case .nfs:
            return selectedNFSExport != nil
        case .webDAV, .sftp, .ftp:
            return true
        }
    }

    public var canNavigateUp: Bool {
        switch selectedTransport {
        case .smb:
            return selectedSMBShare != nil
                && (currentPath != minimumBrowsePath || canReturnToRootList)
        case .nfs:
            return selectedNFSExport != nil
                && (currentPath != minimumBrowsePath || canReturnToRootList)
        case .webDAV, .sftp, .ftp:
            return currentPath != minimumBrowsePath
        }
    }

    private func inferLibraryContentIfUnedited(from path: String) {
        guard !libraryDraft.contentSelectionWasEdited else { return }
        let isAnime = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .contains { component in
                let value = (String(component).removingPercentEncoding ?? String(component)).lowercased()
                return value == "anime"
                    || value == "animes"
                    || value == "anime tv"
                    || value == "anime movies"
                    || value == "anime films"
            }
        libraryDraft.contentType = isAnime ? .anime : .automatic
    }

    public var showsManualRootEntry: Bool {
        !showsCurrentFolder
            && (selectedTransport == .smb || selectedTransport == .nfs)
    }

    public func applyTransport(_ kind: MediaShareTransportKind, doors: [DiscoveredMediaShareBox.Door]? = nil) {
        if selectedTransport != kind {
            workTask?.cancel()
            workTask = nil
            detecting = false
            connectError = nil
            locations = []
            locationLoad = .idle
        }
        selectedTransport = kind
        webDAVProbeResult = nil
        guard let descriptor = descriptor(kind) else { portText = ""; return }
        let door = isDiscoveredAddress ? bestDetectedDoor(for: kind, descriptor: descriptor) : nil
        portText = String(door?.port ?? descriptor.defaultPort)
        if !descriptor.authModes.contains(.token) { authMode = .usernamePassword }
    }

    private func bestDetectedDoor(
        for kind: MediaShareTransportKind,
        descriptor: TransportOnboardingDescriptor
    ) -> DiscoveredMediaShareBox.Door? {
        let doors = detectedDoors.filter { $0.transport == kind }
        guard !doors.isEmpty else { return nil }
        return doors.max {
            let lhs = $0.port ?? descriptor.defaultPort
            let rhs = $1.port ?? descriptor.defaultPort
            let lhsSpecific = lhs != descriptor.defaultPort
            let rhsSpecific = rhs != descriptor.defaultPort
            if lhsSpecific != rhsSpecific { return !lhsSpecific }
            return lhs < rhs
        }
    }

    public func detectedPorts(for kind: MediaShareTransportKind) -> [Int] {
        let descriptor = descriptor(kind)
        let ports = detectedDoors
            .filter { $0.transport == kind }
            .map { $0.port ?? (descriptor?.defaultPort ?? 0) }
        return Array(Set(ports)).sorted()
    }

    public var isDiscoveredAddress: Bool {
        address.lowercased() == detectedHost?.lowercased()
    }

    public var detectedWebDAVScheme: String? {
        guard isDiscoveredAddress, selectedTransport == .webDAV, let port = currentPort else { return nil }
        let schemes = detectedDoors.filter {
            $0.transport == .webDAV && ($0.port ?? descriptor(.webDAV)?.defaultPort) == port
        }.compactMap(\.scheme)
        return schemes.contains("https") ? "https" : schemes.contains("http") ? "http" : nil
    }

    public var canConnect: Bool {
        guard !address.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if let inlinePort = inlinePortComponent(from: address) {
            guard let port = Int(inlinePort), (1...65_535).contains(port) else {
                return false
            }
        }
        let trimmedPort = portText.trimmingCharacters(in: .whitespaces)
        if !trimmedPort.isEmpty {
            guard let port = Int(trimmedPort), (1...65_535).contains(port) else {
                return false
            }
        }
        guard let descriptor = descriptor(selectedTransport) else { return true }
        if descriptor.authModes.isEmpty { return true } // NFS: no creds
        if !descriptor.allowsBlankGuest, authMode == .usernamePassword {
            return !username.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return true
    }

    public var plaintextWarning: LocalizedStringResource? {
        guard let descriptor = descriptor(selectedTransport) else { return nil }
        switch descriptor.plaintextCredentialRisk {
        case .never:
            return nil
        case .always:
            return hasEnteredCredential
                ? "Credentials will be sent without encryption."
                : nil
        case .whenInsecureScheme:
            let scheme = webDAVScheme ?? (portIs(80) ? "http" : nil)
            let insecure = scheme == "http"
            return insecure && hasEnteredCredential
                ? "Credentials will be sent over HTTP."
                : nil
        }
    }

    private func portIs(_ p: Int) -> Bool { Int(portText.trimmingCharacters(in: .whitespaces)) == p }
    private var currentPort: Int? {
        effectivePort(for: selectedTransport, rawAddress: address)
    }

    // MARK: - Connect

    public func connect() {
        workTask?.cancel()
        connectError = nil
        let host = normalizedHost(address)
        let kind = selectedTransport
        let port = effectivePort(for: kind, rawAddress: address)

        guard let descriptor = descriptor(kind) else { return }
        guard descriptor.isImplemented else {
            step = .comingSoon(kind)
            return
        }
        resolvedHost = host
        resolvedPort = port
        switch kind {
        case .smb:
            enterSMBLocation()
        case .webDAV:
            beginWebDAV(rawAddress: address, host: host, port: port)
        case .nfs:
            beginNFSBrowse()
        case .ftp:
            beginFTPBrowse()
        case .sftp:
            beginSFTP(host: host, port: port ?? descriptor.defaultPort)
        }
    }

    private func normalizedHost(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.contains("://")
            ? trimmed
            : "smb://\(trimmed)"
        if let host = URLComponents(string: candidate)?.host {
            return unbracketedHost(host)
        }
        return unbracketedHost(trimmed)
    }

    private func inlinePort(from raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.contains("://")
            ? trimmed
            : "smb://\(trimmed)"
        return URLComponents(string: candidate)?.port
    }

    private func inlinePortComponent(from raw: String) -> String? {
        var authority = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = authority.range(of: "://") {
            authority = String(authority[range.upperBound...])
        }
        if let slash = authority.firstIndex(of: "/") {
            authority = String(authority[..<slash])
        }
        if authority.hasPrefix("["),
           let close = authority.firstIndex(of: "]") {
            let suffix = authority[authority.index(after: close)...]
            guard suffix.first == ":" else { return nil }
            return String(suffix.dropFirst())
        }
        guard authority.filter({ $0 == ":" }).count == 1,
              let colon = authority.firstIndex(of: ":") else {
            return nil
        }
        return String(authority[authority.index(after: colon)...])
    }

    private func unbracketedHost(_ host: String) -> String {
        guard host.hasPrefix("["), host.hasSuffix("]") else { return host }
        return String(host.dropFirst().dropLast())
    }

    private func effectivePort(
        for kind: MediaShareTransportKind,
        rawAddress: String
    ) -> Int? {
        if let inline = inlinePort(from: rawAddress) {
            return (1...65_535).contains(inline) ? inline : nil
        }
        let trimmed = portText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let entered = Int(trimmed),
              (1...65_535).contains(entered) else {
            return nil
        }
        guard entered == descriptor(kind)?.defaultPort else { return entered }
        let scheme = rawAddress.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).lowercased()
        switch kind {
        case .webDAV where scheme.hasPrefix("http://"):
            return 80
        case .webDAV where scheme.hasPrefix("https://"):
            return 443
        case .ftp where scheme.hasPrefix("ftps://"):
            return 990
        case .ftp where scheme.hasPrefix("ftp://"):
            return 21
        default:
            return entered
        }
    }

    private func explicitScheme(from raw: String) -> String? {
        let lower = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if lower.hasPrefix("http://") { return "http" }
        if lower.hasPrefix("https://") { return "https" }
        return nil
    }

    private func enteredPath(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(
            string: candidate
        ) else {
            return "/"
        }
        return normalizedWebDAVPath(components.percentEncodedPath)
    }

    private func enterSMBLocation() {
        step = .pickLocation
        let entered = filesystemPath(from: address)
        let components = entered.split(
            separator: "/",
            omittingEmptySubsequences: true
        ).map(String.init)
        guard let share = components.first else {
            loadSMBShares()
            return
        }
        let subpath = components.dropFirst().joined(separator: "/")
        selectedSMBShare = share
        minimumBrowsePath = joinedSMBPath(share: share, subpath: subpath)
        canReturnToRootList = false
        workTask = Task {
            await self.loadSMBFolders(path: self.minimumBrowsePath)
        }
    }

    // MARK: - NFS / SFTP / FTP (path-entry transports)

    private func filesystemPath(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let candidate = trimmed.contains("://") ? trimmed : "file://\(trimmed)"
        if let components = URLComponents(string: candidate),
           !components.path.isEmpty {
            return normalizedAbsolutePath(components.path)
        }
        guard let slash = trimmed.firstIndex(of: "/") else { return "/" }
        return normalizedAbsolutePath(String(trimmed[slash...]))
    }

    /// Send no credentials while collecting the SSH host key. Authenticate only on a reconnect
    /// pinned to the key the user approved.
    private func beginSFTP(host: String, port: Int) {
        workTask?.cancel()
        detecting = true
        workTask = Task { [sftpProbe] in
            defer { self.detecting = false }
            let result = await sftpProbe.captureHostKey(
                host: host,
                port: port
            )
            if Task.isCancelled { return }
            switch result {
            case .success(let sha256):
                self.pendingSFTPHostKey = sha256
                self.step = .verifyTrust(sha256: sha256)
            case .authenticationFailed:
                self.connectError = "Couldn’t capture this server’s host key."
            case .unreachable:
                self.connectError = "Couldn’t reach that server. Check the address and network."
            case .failed(let message):
                PlozzLog.networking.error("SFTP host-key capture failed: \(message)")
                self.connectError = "Couldn’t connect to this SFTP server."
            case .cancelled:
                break
            }
        }
    }

    public func loadSFTPFolders(path: String) async {
        guard let pin = approvedHostKeyPin else { return }
        let path = normalizedAbsolutePath(path)
        guard isSameOrDescendant(path, of: minimumBrowsePath) else { return }
        currentPath = path
        confirmedPath = path
        locationLoad = .loading
        let host = resolvedHost
        let port = resolvedPort ?? (descriptor(.sftp)?.defaultPort ?? 22)
        let user = username.trimmingCharacters(in: .whitespaces)
        let pass = password
        let result = await sftpProbe.listDirectories(
            host: host,
            port: port,
            username: user,
            password: pass,
            hostKeySHA256: pin,
            path: path
        )
        if Task.isCancelled { return }
        switch result {
        case .success(let dirs):
            locations = dirs.map { LocationItem(name: $0.name, path: $0.path, isBrowsable: true) }
            locationLoad = .loaded
        case .authenticationFailed:
            locationLoad = .badCredentials
        case .unreachable:
            locationLoad = .unreachable
        case .failed(let message):
            PlozzLog.networking.error("SFTP folder listing failed: \(message)")
            locationLoad = .failed("Couldn’t connect to this SFTP server.")
        case .cancelled:
            break
        }
    }

    /// NFS servers can block export enumeration even when they allow mounts, so a failed
    /// listing must leave manual entry available.
    private func beginNFSBrowse() {
        step = .pickLocation
        workTask?.cancel()
        let entered = filesystemPath(from: address)
        if entered == "/" {
            workTask = Task { await self.loadNFSExports() }
        } else {
            selectedNFSExport = entered
            minimumBrowsePath = entered
            canReturnToRootList = false
            workTask = Task { await self.loadNFSFolders(path: entered) }
        }
    }

    public func loadNFSExports() async {
        locationLoad = .loading
        locations = []
        let host = resolvedHost
        let port = resolvedPort
        let result = await nfsProbe.listExports(host: host, port: port)
        if Task.isCancelled { return }
        switch result {
        case .success(let exports):
            if exports.isEmpty {
                locationLoad = .failed("This server didn’t advertise any exports. Enter the export path, e.g. /volume1/Media.")
            } else {
                selectedNFSExport = nil
                currentPath = "/"
                minimumBrowsePath = "/"
                canReturnToRootList = false
                locations = exports.map {
                    LocationItem(
                        name: $0.name,
                        path: normalizedAbsolutePath($0.path),
                        isBrowsable: true
                    )
                }
                locationLoad = .loaded
            }
        case .unreachable:
            locationLoad = .unreachable
        case .permissionDenied:
            locationLoad = .failed("This server didn’t allow listing exports. Enter the export path, e.g. /volume1/Media.")
        case .failed(let message):
            locationLoad = .failed("Couldn’t load locations: \(message)")
        }
    }

    /// NFS servers may refuse subtree mounts. Keep the export as the mount point even when the
    /// library starts in a subfolder.
    public func chooseNFSExport(_ path: String) {
        guard hasValidPathComponents(path) else { return }
        let normalized = normalizedAbsolutePath(path)
        selectedNFSExport = normalized
        minimumBrowsePath = normalized
        canReturnToRootList = true
        workTask?.cancel()
        workTask = Task { await self.loadNFSFolders(path: normalized) }
    }

    public func chooseNFSManualExport() {
        let trimmed = manualShare.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, hasValidPathComponents(trimmed) else { return }
        selectedNFSExport = normalizedAbsolutePath(trimmed)
        confirmedPath = selectedNFSExport ?? "/"
        chooseFilesystemRoot()
    }

    public func loadNFSFolders(path: String) async {
        guard let exportPath = selectedNFSExport else { return }
        let normalizedPath = normalizedAbsolutePath(path)
        guard let relativePath = relativePath(
            normalizedPath,
            below: exportPath
        ) else { return }
        currentPath = normalizedPath
        confirmedPath = normalizedPath
        locationLoad = .loading
        let result = await nfsProbe.listDirectories(
            host: resolvedHost,
            port: resolvedPort,
            exportPath: exportPath,
            relativePath: relativePath
        )
        if Task.isCancelled { return }
        switch result {
        case .success(let directories):
            locations = directories.map {
                LocationItem(
                    name: $0.name,
                    path: normalizedAbsolutePath($0.path),
                    isBrowsable: true
                )
            }
            locationLoad = .loaded
        case .unreachable:
            locationLoad = .unreachable
        case .permissionDenied:
            locationLoad = .failed("This account can’t browse that NFS folder.")
        case .failed(let message):
            PlozzLog.networking.error("NFS folder listing failed: \(message)")
            locationLoad = .failed("Couldn’t browse this NFS folder.")
        }
    }

    private func beginFTPBrowse() {
        workTask?.cancel()
        detecting = true
        let start = filesystemPath(from: address)
        let host = resolvedHost
        let scheme = ftpScheme(from: address, port: resolvedPort)
        let user = username.trimmingCharacters(in: .whitespaces)
        let pass = password
        workTask = Task { [ftpProbe] in
            defer { self.detecting = false }
            let result = await ftpProbe.listDirectories(
                host: host,
                port: self.resolvedPort,
                isImplicitTLS: scheme == "ftps",
                username: user,
                password: pass,
                trustPinSHA256: nil,
                path: start
            )
            if Task.isCancelled { return }
            switch result {
            case .success(let dirs):
                self.minimumBrowsePath = start
                self.currentPath = start
                self.confirmedPath = start
                self.locations = dirs.map { LocationItem(name: $0.name, path: $0.path, isBrowsable: true) }
                self.locationLoad = .loaded
                self.step = .pickLocation
            case .authenticationFailed:
                self.connectError = "That username or password was rejected."
            case .unreachable:
                self.connectError = "Couldn’t reach that server. Check the address and network."
            case .failed(let message):
                PlozzLog.networking.error("FTP folder browse failed: \(message)")
                self.connectError = "Couldn’t connect to this FTP server."
            case .cancelled:
                break
            }
        }
    }

    public func loadFTPFolders(path: String) async {
        let path = normalizedAbsolutePath(path)
        guard isSameOrDescendant(path, of: minimumBrowsePath) else { return }
        currentPath = path
        confirmedPath = path
        locationLoad = .loading
        let host = resolvedHost
        let scheme = ftpScheme(from: address, port: resolvedPort)
        let user = username.trimmingCharacters(in: .whitespaces)
        let pass = password
        let result = await ftpProbe.listDirectories(
            host: host,
            port: resolvedPort,
            isImplicitTLS: scheme == "ftps",
            username: user,
            password: pass,
            trustPinSHA256: nil,
            path: path
        )
        if Task.isCancelled { return }
        switch result {
        case .success(let dirs):
            locations = dirs.map { LocationItem(name: $0.name, path: $0.path, isBrowsable: true) }
            locationLoad = .loaded
        case .authenticationFailed:
            locationLoad = .badCredentials
        case .unreachable:
            locationLoad = .unreachable
        case .failed(let message):
            PlozzLog.networking.error("FTP folder listing failed: \(message)")
            locationLoad = .failed("Couldn’t connect to this FTP server.")
        case .cancelled:
            break
        }
    }

    private func makeFTPURL(scheme: String, path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = resolvedHost.contains(":") ? "[\(resolvedHost)]" : resolvedHost
        let defaultPort = scheme == "ftps" ? 990 : 21
        if let port = resolvedPort, port != defaultPort { comps.port = port }
        comps.path = path == "/" ? "" : path
        return comps.url
    }

    private func ftpScheme(from raw: String, port: Int?) -> String {
        let lower = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if lower.hasPrefix("ftps://") { return "ftps" }
        if lower.hasPrefix("ftp://") { return "ftp" }
        return port == 990 ? "ftps" : "ftp"
    }

    public func chooseFilesystemRoot() {
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let path = confirmedPath
        inferLibraryContentIfUnedited(from: path)
        let resolvedName = name.isEmpty
            ? defaultLibraryName(
                path: path,
                fallback: resolvedHost,
                transport: selectedTransport
            )
            : name
        let libraryConfiguration = libraryConfiguration(defaultName: resolvedName)
        switch selectedTransport {
        case .nfs:
            guard let exportPath = selectedNFSExport,
                  let subpath = relativePath(path, below: exportPath) else {
                return
            }
            onMediaShareConfigured(.nfs(NFSShareConfiguration(
                host: resolvedHost,
                port: resolvedPort,
                exportPath: exportPath,
                subpath: subpath,
                displayName: resolvedName,
                libraryConfiguration: libraryConfiguration
            )))
        case .sftp:
            let user = username.trimmingCharacters(in: .whitespaces)
            guard !user.isEmpty,
                  let pinData = approvedHostKeyPin,
                  let pin = try? SHA256Fingerprint(bytes: pinData) else { return }
            onMediaShareConfigured(.sftp(SFTPShareConfiguration(
                host: resolvedHost,
                port: resolvedPort,
                path: path,
                username: user,
                password: password,
                hostKeyPin: pin,
                displayName: resolvedName,
                libraryConfiguration: libraryConfiguration
            )))
        case .ftp:
            let scheme = ftpScheme(from: address, port: resolvedPort)
            guard let url = makeFTPURL(scheme: scheme, path: path) else {
                connectError = "That doesn’t look like a valid address."
                return
            }
            let user = username.trimmingCharacters(in: .whitespaces)
            let auth: MediaShareFTPAuth = (user.isEmpty && password.isEmpty)
                ? .anonymous
                : .password(username: user, password: password)
            onMediaShareConfigured(.ftp(FTPShareConfiguration(
                baseURL: url,
                auth: auth,
                trustPin: nil,
                displayName: resolvedName,
                libraryConfiguration: libraryConfiguration
            )))
        case .smb, .webDAV:
            break
        }
    }

    private func libraryConfiguration(
        defaultName: String
    ) -> MediaShareLibraryConfiguration {
        MediaShareLibraryConfiguration(
            name: defaultName,
            contentType: libraryContentType
        )
    }

    private func defaultLibraryName(
        path: String,
        fallback: String,
        transport: MediaShareTransportKind
    ) -> String {
        MediaShareAccountConfigurationService.defaultShareName(
            path: path,
            host: fallback,
            transport: transport
        )
    }

    public func loadSMBShares() {
        workTask?.cancel()
        locationLoad = .loading
        locations = []
        selectedSMBShare = nil
        currentPath = "/"
        minimumBrowsePath = "/"
        canReturnToRootList = false
        let host = resolvedHost, port = resolvedPort
        let user = username, pass = password
        workTask = Task { [smbProbe] in
            let result = await smbProbe.listShares(
                host: host,
                port: port,
                username: user,
                password: pass
            )
            if Task.isCancelled { return }
            switch result {
            case .success(let shares):
                self.locations = shares.map {
                    LocationItem(
                        name: $0.name,
                        path: $0.path,
                        isBrowsable: true
                    )
                }
                self.locationLoad = .loaded
            case .authenticationRequired:
                self.locationLoad = .needsAuth
            case .credentialsRejected:
                self.locationLoad = .badCredentials
            case .unreachable:
                self.locationLoad = .unreachable
            case .failed(let reason):
                PlozzLog.networking.error("SMB share listing failed: \(reason)")
                self.locationLoad = .failed(
                    "Something went wrong talking to this server."
                )
            case .cancelled:
                break
            }
        }
    }

    public func loadSMBFolders(path: String) async {
        let normalizedPath = normalizedRelativePath(path)
        let components = normalizedPath.split(
            separator: "/",
            omittingEmptySubsequences: true
        ).map(String.init)
        guard let share = components.first else { return }
        if selectedSMBShare == nil {
            selectedSMBShare = share
            minimumBrowsePath = share
        }
        guard selectedSMBShare == share,
              isSameOrDescendant(
                normalizedPath,
                of: minimumBrowsePath,
                separator: "/"
              ) else { return }
        let relativePath = components.dropFirst().joined(separator: "/")
        currentPath = normalizedPath
        confirmedPath = normalizedPath
        locationLoad = .loading
        let result = await smbProbe.listDirectories(
            host: resolvedHost,
            port: resolvedPort,
            share: share,
            username: username,
            password: password,
            relativePath: relativePath
        )
        if Task.isCancelled { return }
        switch result {
        case .success(let directories):
            locations = directories.map {
                LocationItem(
                    name: $0.name,
                    path: joinedSMBPath(share: share, subpath: $0.path),
                    isBrowsable: true
                )
            }
            locationLoad = .loaded
        case .authenticationRequired:
            locationLoad = .needsAuth
        case .credentialsRejected:
            locationLoad = .badCredentials
        case .unreachable:
            locationLoad = .unreachable
        case .failed(let reason):
            PlozzLog.networking.error("SMB folder listing failed: \(reason)")
            locationLoad = .failed("Couldn’t browse this SMB folder.")
        case .cancelled:
            break
        }
    }

    // MARK: - WebDAV (real backend)

    private func beginWebDAV(
        rawAddress: String,
        host: String,
        port: Int?
    ) {
        let path = enteredPath(from: rawAddress)
        if let scheme = webDAVScheme {
            guard let url = makeWebDAVURL(
                scheme: scheme,
                host: host,
                port: port,
                path: path
            ) else {
                connectError = "That doesn’t look like a valid address."
                return
            }
            beginWebDAV(url: url)
            return
        }

        detectWebDAVScheme(host: host, port: port, path: path)
    }

    private func makeWebDAVURL(
        scheme: String,
        host: String,
        port: Int?,
        path: String
    ) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host.contains(":") ? "[\(host)]" : host
        if let port, port != (scheme == "https" ? 443 : 80) { comps.port = port }
        comps.percentEncodedPath = path == "/" ? "" : path
        return comps.url
    }

    /// Probe without credentials. If detection finds only HTTP, show the plaintext warning
    /// before sending any credentials already on the form.
    private func detectWebDAVScheme(
        host: String,
        port: Int?,
        path: String
    ) {
        guard let port else {
            connectError = "Enter a port for this WebDAV server."
            return
        }
        detecting = true
        workTask = Task { [serviceProbe] in
            defer { self.detecting = false }
            let candidates: [(String, MediaShareServiceProbeKind)] = [
                ("https", .webDAVHTTPS),
                ("http", .webDAVHTTP),
            ]
            for (scheme, probeKind) in candidates {
                let confirmed = await serviceProbe.confirms(
                    host: host,
                    target: TransportSweepTarget(
                        port: port,
                        probe: probeKind
                    ),
                    timeout: 2.5
                )
                if Task.isCancelled { return }
                guard confirmed else { continue }

                self.webDAVProbeResult = (host, port, scheme)
                if scheme == "http", self.hasEnteredCredential {
                    self.connectError =
                        "This WebDAV server uses HTTP. Review the security warning, then Connect again."
                    return
                }
                guard let url = self.makeWebDAVURL(
                    scheme: scheme,
                    host: host,
                    port: port,
                    path: path
                ) else {
                    self.connectError =
                        "That doesn’t look like a valid address."
                    return
                }
                self.beginWebDAV(url: url)
                return
            }
            self.connectError =
                "Couldn’t determine whether this WebDAV server uses HTTP or HTTPS."
        }
    }

    private var hasEnteredCredential: Bool {
        switch authMode {
        case .token:
            return !token.trimmingCharacters(in: .whitespaces).isEmpty
        case .usernamePassword:
            return !username.trimmingCharacters(in: .whitespaces).isEmpty
                || !password.isEmpty
        }
    }

    private func beginWebDAV(url: URL) {
        workTask?.cancel()
        detecting = true
        workTask = Task {
            defer { self.detecting = false }
            if url.scheme?.lowercased() == "https" {
                let preflight = await self.webDAVProbe.preflightTrust(url: url)
                if Task.isCancelled { return }
                switch preflight {
                case .systemTrusted:
                    self.trust = .system; self.approvedPin = nil
                case .needsApproval(let sha256):
                    self.pendingWebDAVURL = url
                    self.step = .verifyTrust(sha256: sha256)
                    return
                case .unreachable:
                    self.connectError = "Couldn’t reach that server. Check the address and network."
                    return
                }
            } else {
                self.trust = .system; self.approvedPin = nil
            }
            await self.validateAndBrowseWebDAV(url: url)
        }
    }

    private var pendingWebDAVURL: URL?

    public func approveTrust() {
        guard case .verifyTrust(let sha256) = step else { return }
        if let hostKey = pendingSFTPHostKey {
            pendingSFTPHostKey = nil
            approvedHostKeyPin = hostKey
            step = .pickLocation
            let start = filesystemPath(from: address)
            minimumBrowsePath = start
            workTask?.cancel()
            workTask = Task { await self.loadSFTPFolders(path: start) }
            return
        }
        guard let url = pendingWebDAVURL else { return }
        trust = .pinnedLeaf(sha256: sha256)
        approvedPin = sha256
        workTask?.cancel()
        workTask = Task {
            await self.validateAndBrowseWebDAV(url: url)
        }
    }

    public func rejectTrust() {
        trust = .system; approvedPin = nil
        pendingWebDAVURL = nil
        pendingSFTPHostKey = nil
        approvedHostKeyPin = nil
        step = .connect
    }

    private func validateAndBrowseWebDAV(url: URL) async {
        let credential = webDAVCredential()
        let validation = await webDAVProbe.validate(
            url: url,
            credential: credential,
            trust: trust
        )
        if Task.isCancelled { return }
        switch validation {
        case .success:
            break
        case .failure(let error):
            self.connectError = Self.webDAVMessage(error)
            self.step = .connect
            return
        }
        webDAVOriginURL = originURL(of: url)
        let start = enteredPath(from: url.absoluteString)
        minimumBrowsePath = start
        await loadWebDAVFolders(path: start)
        if !Task.isCancelled, connectError == nil { step = .pickLocation }
    }

    private var webDAVOriginURL: URL?

    public func loadWebDAVFolders(path: String) async {
        guard let origin = webDAVOriginURL else { return }
        let path = normalizedWebDAVPath(path)
        guard isSameOrDescendant(path, of: minimumBrowsePath) else { return }
        currentPath = path
        confirmedPath = path
        locationLoad = .loading
        let result = await webDAVProbe.listFolders(
            url: origin,
            path: path,
            credential: webDAVCredential(),
            trust: trust
        )
        if Task.isCancelled { return }
        switch result {
        case .success(let folders):
            locations = folders.map { LocationItem(name: $0.name, path: $0.path, isBrowsable: true) }
            locationLoad = .loaded
        case .failure(let error):
            locationLoad = .failed(Self.webDAVMessage(error))
        }
    }

    private func webDAVCredential() -> WebDAVCredential {
        switch authMode {
        case .token:
            return token.isEmpty ? .anonymous : .bearerToken(token.trimmingCharacters(in: .whitespaces))
        case .usernamePassword:
            if username.isEmpty && password.isEmpty { return .anonymous }
            return .password(username: username.trimmingCharacters(in: .whitespaces), password: password, policy: .automatic)
        }
    }

    private var webDAVShareAuth: MediaShareWebDAVAuth {
        switch authMode {
        case .token:
            return token.isEmpty ? .anonymous : .bearer(token: token.trimmingCharacters(in: .whitespaces))
        case .usernamePassword:
            if username.isEmpty && password.isEmpty { return .anonymous }
            return .password(username: username.trimmingCharacters(in: .whitespaces), password: password)
        }
    }

    private func originURL(of url: URL) -> URL? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = ""; comps.query = nil; comps.fragment = nil
        return comps.url
    }

    // MARK: - Saving

    public func chooseSMBShare(_ path: String) {
        guard hasValidPathComponents(path) else { return }
        let normalized = normalizedRelativePath(path)
        inferLibraryContentIfUnedited(from: normalized)
        let components = normalized.split(
            separator: "/",
            omittingEmptySubsequences: true
        ).map(String.init)
        guard let share = components.first else { return }
        let subpath = components.dropFirst().joined(separator: "/")
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let resolvedName = name.isEmpty
            ? (components.last ?? resolvedHost)
            : name
        onSMBConfigured(ShareDraft(
            host: resolvedHost,
            port: resolvedPort,
            share: share,
            username: username.trimmingCharacters(in: .whitespaces),
            password: password,
            displayName: resolvedName,
            subpath: subpath,
            libraryConfiguration: libraryConfiguration(defaultName: resolvedName)
        ))
    }

    public func chooseWebDAVFolder(_ path: String) {
        guard let origin = webDAVOriginURL,
              var comps = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return }
        let path = normalizedWebDAVPath(path)
        inferLibraryContentIfUnedited(from: path)
        comps.percentEncodedPath = path == "/" ? "" : path
        guard let baseURL = comps.url else { return }
        let pin = approvedPin.flatMap { try? SHA256Fingerprint(bytes: $0) }
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let resolvedName = name.isEmpty
            ? defaultLibraryName(
                path: path,
                fallback: resolvedHost,
                transport: .webDAV
            )
            : name
        onWebDAVConfigured(WebDAVShareConfiguration(
            baseURL: baseURL,
            auth: webDAVShareAuth,
            trustPin: pin,
            displayName: resolvedName,
            libraryConfiguration: libraryConfiguration(defaultName: resolvedName)
        ))
    }

    public func selectLocation(_ item: LocationItem) {
        guard item.isBrowsable else { return }
        workTask?.cancel()
        switch selectedTransport {
        case .smb:
            if selectedSMBShare == nil {
                selectedSMBShare = item.path
                minimumBrowsePath = item.path
                canReturnToRootList = true
            }
            workTask = Task { await self.loadSMBFolders(path: item.path) }
        case .nfs:
            if selectedNFSExport == nil {
                selectedNFSExport = normalizedAbsolutePath(item.path)
                minimumBrowsePath = selectedNFSExport ?? "/"
                canReturnToRootList = true
            }
            workTask = Task { await self.loadNFSFolders(path: item.path) }
        case .webDAV:
            workTask = Task { await self.loadWebDAVFolders(path: item.path) }
        case .sftp:
            workTask = Task { await self.loadSFTPFolders(path: item.path) }
        case .ftp:
            workTask = Task { await self.loadFTPFolders(path: item.path) }
        }
    }

    public func browseManualLocation() {
        let entered = manualShare.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty, hasValidPathComponents(entered) else { return }
        workTask?.cancel()
        switch selectedTransport {
        case .smb:
            let path = normalizedRelativePath(entered)
            guard let share = path.split(
                separator: "/",
                omittingEmptySubsequences: true
            ).first.map(String.init) else { return }
            selectedSMBShare = share
            minimumBrowsePath = path
            canReturnToRootList = false
            workTask = Task { await self.loadSMBFolders(path: path) }
        case .nfs:
            let path = normalizedAbsolutePath(entered)
            selectedNFSExport = path
            minimumBrowsePath = path
            canReturnToRootList = false
            workTask = Task { await self.loadNFSFolders(path: path) }
        case .webDAV, .sftp, .ftp:
            break
        }
    }

    public func useCurrentFolder() {
        switch selectedTransport {
        case .smb:
            chooseSMBShare(currentPath)
        case .nfs, .sftp, .ftp:
            chooseFilesystemRoot()
        case .webDAV:
            chooseWebDAVFolder(currentPath)
        }
    }

    public func navigateUp() {
        guard canNavigateUp else { return }
        workTask?.cancel()
        switch selectedTransport {
        case .smb:
            if currentPath == minimumBrowsePath {
                loadSMBShares()
            } else {
                let parent = parentPath(currentPath, absolute: false)
                workTask = Task {
                    await self.loadSMBFolders(path: parent)
                }
            }
        case .nfs:
            if currentPath == minimumBrowsePath {
                selectedNFSExport = nil
                workTask = Task { await self.loadNFSExports() }
            } else {
                let parent = parentPath(currentPath, absolute: true)
                workTask = Task {
                    await self.loadNFSFolders(path: parent)
                }
            }
        case .webDAV:
            workTask = Task {
                await self.loadWebDAVFolders(
                    path: parentPath(currentPath, absolute: true)
                )
            }
        case .sftp:
            workTask = Task {
                await self.loadSFTPFolders(
                    path: parentPath(currentPath, absolute: true)
                )
            }
        case .ftp:
            workTask = Task {
                await self.loadFTPFolders(
                    path: parentPath(currentPath, absolute: true)
                )
            }
        }
    }

    public func retryLocations() {
        workTask?.cancel()
        switch selectedTransport {
        case .smb:
            if selectedSMBShare == nil {
                loadSMBShares()
            } else {
                workTask = Task {
                    await self.loadSMBFolders(path: currentPath)
                }
            }
        case .nfs:
            if selectedNFSExport == nil {
                workTask = Task { await self.loadNFSExports() }
            } else {
                workTask = Task {
                    await self.loadNFSFolders(path: currentPath)
                }
            }
        case .webDAV:
            workTask = Task {
                await self.loadWebDAVFolders(path: currentPath)
            }
        case .sftp:
            workTask = Task {
                await self.loadSFTPFolders(path: currentPath)
            }
        case .ftp:
            workTask = Task {
                await self.loadFTPFolders(path: currentPath)
            }
        }
    }

    // MARK: - Back navigation

    public func backToDevices() {
        workTask?.cancel()
        step = .chooseDevice
        resetForm()
        selectedTransport = .smb
        detectedDoors = []
        startScan()
    }

    public func backToConnect() {
        workTask?.cancel()
        step = .connect
        locations = []; locationLoad = .idle
        currentPath = "/"
        confirmedPath = "/"
        selectedSMBShare = nil
        selectedNFSExport = nil
        minimumBrowsePath = "/"
        canReturnToRootList = false
    }

    private func normalizedAbsolutePath(_ path: String) -> String {
        let normalized = normalizedRelativePath(path)
        return normalized.isEmpty ? "/" : "/\(normalized)"
    }

    private static let webDAVPathSegmentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private func normalizedWebDAVPath(_ path: String) -> String {
        let encodedSegments = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
            .map { segment in
                let decoded = segment.removingPercentEncoding ?? segment
                return decoded.addingPercentEncoding(
                    withAllowedCharacters: Self.webDAVPathSegmentAllowed
                ) ?? segment
            }
        return encodedSegments.isEmpty
            ? "/"
            : "/" + encodedSegments.joined(separator: "/")
    }

    private func normalizedRelativePath(_ path: String) -> String {
        path.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .joined(separator: "/")
    }

    private func hasValidPathComponents(_ path: String) -> Bool {
        guard !path.contains("\0") else { return false }
        return path.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .allSatisfy { $0 != "." && $0 != ".." }
    }

    private func joinedSMBPath(share: String, subpath: String) -> String {
        let normalizedSubpath = normalizedRelativePath(subpath)
        return normalizedSubpath.isEmpty
            ? normalizedRelativePath(share)
            : "\(normalizedRelativePath(share))/\(normalizedSubpath)"
    }

    private func relativePath(_ path: String, below root: String) -> String? {
        let path = normalizedAbsolutePath(path)
        let root = normalizedAbsolutePath(root)
        guard isSameOrDescendant(path, of: root) else { return nil }
        guard path != root else { return "" }
        let prefix = root == "/" ? "/" : root + "/"
        return String(path.dropFirst(prefix.count))
    }

    private func isSameOrDescendant(
        _ path: String,
        of root: String,
        separator: Character = "/"
    ) -> Bool {
        guard path != root else { return true }
        let prefix = root == String(separator)
            ? String(separator)
            : root + String(separator)
        return path.hasPrefix(prefix)
    }

    private func parentPath(_ path: String, absolute: Bool) -> String {
        let normalized = absolute
            ? normalizedAbsolutePath(path)
            : normalizedRelativePath(path)
        guard let separator = normalized.lastIndex(of: "/") else {
            return absolute ? "/" : normalized
        }
        let parent = String(normalized[..<separator])
        return parent.isEmpty && absolute ? "/" : parent
    }

    // MARK: - Copy

    private static func webDAVMessage(_ error: WebDAVOnboardingError) -> LocalizedStringResource {
        switch error {
        case .invalidURL: return "That doesn’t look like a valid web address."
        case .notSecure: return "A credential requires a secure (https://) address."
        case .unreachable: return "Couldn’t reach that server. Check the address and network."
        case .untrusted: return "Couldn’t verify this server’s certificate."
        case .authenticationFailed: return "That username, password, or token was rejected."
        case .notWebDAV: return "That server didn’t respond as a WebDAV share (some need a /dav path)."
        case .forbidden: return "This account can’t browse that location."
        case .serverError: return "The server had a problem. Try again in a moment."
        case .cancelled: return "The request was cancelled."
        }
    }
}
