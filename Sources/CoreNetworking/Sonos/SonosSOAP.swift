import Foundation

/// UPnP services Plozz talks to on port 1400.
enum SonosService {
    case renderingControl
    case deviceProperties
    case zoneGroupTopology

    var urn: String {
        switch self {
        case .renderingControl: "urn:schemas-upnp-org:service:RenderingControl:1"
        case .deviceProperties: "urn:schemas-upnp-org:service:DeviceProperties:1"
        case .zoneGroupTopology: "urn:schemas-upnp-org:service:ZoneGroupTopology:1"
        }
    }

    var controlPath: String {
        switch self {
        case .renderingControl: "/MediaRenderer/RenderingControl/Control"
        case .deviceProperties: "/DeviceProperties/Control"
        case .zoneGroupTopology: "/ZoneGroupTopology/Control"
        }
    }
}

/// Builds SOAP requests and parses responses. No I/O of its own.
struct SonosSOAP: Sendable {
    let transport: SonosHTTPTransport
    var timeout: TimeInterval = 3

    static func url(host: String, path: String) throws -> URL {
        // Only `ip:port` / `hostname:port` — never a full URL or a path.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
        guard !host.isEmpty, host.unicodeScalars.allSatisfy(allowed.contains),
              let url = URL(string: "http://\(host)\(path)") else { throw SonosError.invalidHost }
        return url
    }

    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func envelope(service: SonosService, action: String, arguments: [(String, String)]) -> String {
        let body = arguments.map { "<\($0.0)>\(escape($0.1))</\($0.0)>" }.joined()
        return """
        <?xml version="1.0" encoding="utf-8"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:\(action) xmlns:u="\(service.urn)">\(body)</u:\(action)></s:Body></s:Envelope>
        """
    }

    func request(host: String, service: SonosService, action: String, arguments: [(String, String)]) throws -> URLRequest {
        var request = URLRequest(url: try Self.url(host: host, path: service.controlPath), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service.urn)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(Self.envelope(service: service, action: action, arguments: arguments).utf8)
        return request
    }

    /// Output arguments of `<action>Response`, keyed by name.
    static func parseResponse(_ data: Data, status: Int, action: String) throws -> [String: String] {
        guard let root = SonosXML.parse(data) else {
            throw status == 200 ? SonosError.badResponse : SonosError.fault(code: nil)
        }
        if let fault = root.first("Fault") ?? (status == 200 ? nil : root) {
            let code = fault.first("errorCode")?.text.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SonosError.fault(code: code.flatMap(Int.init))
        }
        guard status == 200, let response = root.first("\(action)Response") else { throw SonosError.badResponse }
        var result: [String: String] = [:]
        for child in response.children { result[child.name] = child.text }
        return result
    }

    @discardableResult
    func call(
        host: String,
        service: SonosService,
        action: String,
        arguments: [(String, String)] = []
    ) async throws -> [String: String] {
        let request = try request(host: host, service: service, action: action, arguments: arguments)
        let (data, status) = try await transport.send(request)
        return try Self.parseResponse(data, status: status, action: action)
    }

    func fetchDescription(host: String, timeout: TimeInterval? = nil) async throws -> Data {
        let url = try Self.url(host: host, path: "/xml/device_description.xml")
        let (data, status) = try await transport.send(URLRequest(url: url, timeoutInterval: timeout ?? self.timeout))
        guard status == 200 else { throw SonosError.badResponse }
        return data
    }
}
