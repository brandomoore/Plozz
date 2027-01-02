import CoreModels
import Foundation

public struct SonosReader: Sendable {
    public struct Volume: Equatable, Sendable {
        public let level: Int
        public let muted: Bool
    }

    private static let client: URLSessionHTTPClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 5
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSessionHTTPClient(session: URLSession(configuration: configuration))
    }()

    private let http: any HTTPClient
    private let url: URL

    public init(address: String, http: (any HTTPClient)? = nil) throws {
        guard let octets = SourceLocalityClassifier.leadingIPv4(address),
              octets.map(String.init).joined(separator: ".") == address,
              octets.first != 127, SourceLocalityClassifier.classify(host: address) == .local,
              let url = URL(string: "http://\(address):1400") else { throw URLError(.badURL) }
        self.url = url
        self.http = http ?? Self.client
    }

    public func speaker(homeTheaterOnly: Bool = false) async throws -> SonosSpeaker {
        let fields = try await read(Endpoint(path: "/xml/device_description.xml"), parent: "device")
        guard let id = fields["UDN"], id.hasPrefix("uuid:RINCON_"),
              let room = fields["roomName"] ?? fields["friendlyName"], !room.isEmpty,
              let address = url.host else { throw AppError.invalidResponse }
        if homeTheaterOnly, !Self.hasTVInput(fields) { throw AppError.invalidResponse }
        return SonosSpeaker(address: address, id: id, room: room, modelName: fields["modelName"])
    }

    private static func hasTVInput(_ fields: [String: String]) -> Bool {
        if let word = fields["feature2"]?.lowercased(),
           let flags = word.hasPrefix("0x") ? UInt32(word.dropFirst(2), radix: 16) : UInt32(word) {
            let homeTheaterSource: UInt32 = 0x200000
            return flags & homeTheaterSource != 0
        }
        guard let model = fields["modelName"]?.lowercased() else { return false }
        return ["arc", "arc sl", "arc ultra", "beam", "beam ultra", "playbar", "playbase", "ray", "sonos amp"]
            .contains { model == $0 || model.hasSuffix(" " + $0) }
    }

    public func volume() async throws -> Volume {
        async let level = query(.volume)
        async let mute = query(.mute)
        let (value, flag) = try await (level, mute)
        guard (0...100).contains(value), flag == 0 || flag == 1 else { throw AppError.invalidResponse }
        return Volume(level: value, muted: flag == 1)
    }

    public func audioFormat() async throws -> String? {
        Self.format(try await query(.zone))
    }

    private enum Query: String {
        case volume = "GetVolume", mute = "GetMute", zone = "GetZoneInfo"
        var field: String {
            switch self {
            case .volume: "CurrentVolume"
            case .mute: "CurrentMute"
            case .zone: "HTAudioIn"
            }
        }
    }

    private func query(_ query: Query) async throws -> Int {
        let service = query == .zone ? "DeviceProperties" : "RenderingControl"
        let path = query == .zone ? "/DeviceProperties/Control" : "/MediaRenderer/RenderingControl/Control"
        let urn = "urn:schemas-upnp-org:service:\(service):1"
        let action = query.rawValue
        let arguments = query == .zone ? "" : "<InstanceID>0</InstanceID><Channel>Master</Channel>"
        let body = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body><u:\(action) xmlns:u="\(urn)">\(arguments)</u:\(action)></s:Body></s:Envelope>
        """
        let endpoint = Endpoint(method: .post, path: path, headers: [
            "Content-Type": "text/xml; charset=\"utf-8\"", "SOAPACTION": "\"\(urn)#\(action)\""
        ], body: Data(body.utf8))
        let fields = try await read(endpoint, parent: "\(action)Response")
        guard let raw = fields[query.field], let value = Int(raw) else { throw AppError.invalidResponse }
        return value
    }

    private func read(_ endpoint: Endpoint, parent: String) async throws -> [String: String] {
        var request = endpoint
        request.maximumResponseBytes = 128 * 1024
        request.redirectPolicy = .doNotFollow
        request.redactsURLForLogging = true
        let (data, _) = try await http.send(request, baseURL: url)
        return try SonosFields(parent).parse(data)
    }

    static func format(_ code: Int) -> String? {
        guard let value = UInt32(exactly: code) else { return nil }
        switch value {
        case 2: return "Stereo PCM"
        case 7: return "Dolby Digital 2.0"
        case 18: return "Dolby Digital 5.1"
        default: break
        }
        let codec = value & 0xffff
        if [59, 61, 63].contains(codec) { return "Dolby Atmos" }
        let main = value >> 24
        let lfe = (value >> 20) & 15
        let height = (value >> 16) & 15
        guard main > 0 else { return nil }
        let layout = "\(main).\(lfe)" + (height == 0 ? "" : ".\(height)")
        switch codec {
        case 2: return layout == "2.0" ? "Stereo PCM" : "Multichannel PCM \(layout)"
        case 56, 57: return "Dolby Digital \(layout)"
        case 58: return "Dolby Digital Plus \(layout)"
        case 60: return "Dolby TrueHD \(layout)"
        case 62: return "Dolby Multichannel PCM \(layout)"
        case 64: return "MPEG AAC \(layout)"
        case 65...67: return "DTS \(layout)"
        default: return nil
        }
    }
}

private final class SonosFields: NSObject, XMLParserDelegate {
    private let parent: String
    private var path: [String] = []
    private var text = ""
    private var fields: [String: String] = [:]

    init(_ parent: String) { self.parent = parent }

    func parse(_ data: Data) throws -> [String: String] {
        guard !data.contains(0), let xml = String(data: data, encoding: .utf8),
              xml.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              xml.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { throw AppError.invalidResponse }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse() else { throw AppError.invalidResponse }
        return fields
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        path.append(elementName)
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        path.removeLast()
        guard path.last == parent, parent != "device" || path.count == 2 else { return }
        fields[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
