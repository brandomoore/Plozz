import Foundation

public enum PropfindDepth: String, Sendable {
    case zero = "0"
    case one = "1"
}

public enum WebDAVRequestBuilder {
    public static func options(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "OPTIONS"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return request
    }

    public static func propfind(url: URL, depth: PropfindDepth) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(depth.rawValue, forHTTPHeaderField: "Depth")
        request.setValue("application/xml, text/xml", forHTTPHeaderField: "Accept")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.httpBody = Data(
            """
            <?xml version="1.0" encoding="utf-8"?>
            <D:propfind xmlns:D="DAV:">
              <D:allprop/>
            </D:propfind>
            """.utf8
        )
        return request
    }

    public static func get(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }
}
