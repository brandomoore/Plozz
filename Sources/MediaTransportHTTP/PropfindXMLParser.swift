import CoreModels
import Foundation

public enum PropfindXMLParser {
    public static func parse(
        data: Data,
        root: WebDAVRoot,
        requestPath: String,
        limits: PropfindParseLimits = .default,
        includeSelfEntry: Bool = false
    ) throws -> [WebDAVEntry] {
        return try runParser(
            data: data,
            root: root,
            requestPath: requestPath,
            limits: limits,
            includeSelfEntry: includeSelfEntry
        ).entries
    }

    static func validateCollection(data: Data, root: WebDAVRoot, requestPath: String) throws {
        let result = try runParser(
            data: data, root: root, requestPath: requestPath, limits: .default, includeSelfEntry: true
        )
        let selfEntries = result.entries.filter {
            WebDAVPathPolicy.isSelfEntry(resolvedPath: $0.resolvedPath, requestPath: requestPath)
        }
        if selfEntries.count == 1, selfEntries[0].isCollection { return }

        // Some servers ignore Depth: 0 and return only children. This proves the directory
        // is browsable, not the identity or metadata of a file.
        let parent = requestPath.split(separator: "/")
        guard selfEntries.isEmpty, result.allResponsesHaveResourceType, !result.entries.isEmpty,
              result.entries.allSatisfy({ entry in
                  let parts = entry.resolvedPath.split(separator: "/")
                  return parts.count == parent.count + 1 && parts.starts(with: parent)
              }) else {
            throw TransportError.malformedMultistatus(reason: "configured WebDAV root is not a proven collection")
        }
    }

    public static func parse(
        stream: InputStream,
        root: WebDAVRoot,
        requestPath: String,
        limits: PropfindParseLimits = .default,
        includeSelfEntry: Bool = false
    ) throws -> [WebDAVEntry] {
        let bounded = BoundedInputStream(stream: stream, limit: limits.maxResponseBytes)
        let parser = XMLParser(stream: bounded)
        return try runParser(
            parser: parser,
            boundedStream: bounded,
            root: root,
            requestPath: requestPath,
            limits: limits,
            includeSelfEntry: includeSelfEntry
        ).entries
    }

    private static func runParser(
        data: Data,
        root: WebDAVRoot,
        requestPath: String,
        limits: PropfindParseLimits,
        includeSelfEntry: Bool
    ) throws -> MultistatusParserDelegate {
        guard data.count <= limits.maxResponseBytes else {
            throw TransportError.responseTooLarge(limitBytes: limits.maxResponseBytes)
        }
        let parser = XMLParser(data: data)
        return try runParser(
            parser: parser,
            boundedStream: nil,
            root: root,
            requestPath: requestPath,
            limits: limits,
            includeSelfEntry: includeSelfEntry
        )
    }

    private static func runParser(
        parser: XMLParser,
        boundedStream: BoundedInputStream?,
        root: WebDAVRoot,
        requestPath: String,
        limits: PropfindParseLimits,
        includeSelfEntry: Bool
    ) throws -> MultistatusParserDelegate {
        let delegate = MultistatusParserDelegate(
            root: root,
            requestPath: requestPath,
            maxEntries: limits.maxEntries,
            includeSelfEntry: includeSelfEntry
        )
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false

        let succeeded = parser.parse()
        if boundedStream?.exceededLimit == true {
            throw TransportError.responseTooLarge(limitBytes: limits.maxResponseBytes)
        }
        if let limitError = delegate.limitError {
            throw limitError
        }
        if let policyError = delegate.policyError {
            throw policyError
        }
        if let documentError = delegate.documentError {
            throw documentError
        }
        guard succeeded else {
            let reason = parser.parserError?.localizedDescription ?? delegate.firstParseErrorDescription ?? "unknown XML parse failure"
            throw TransportError.malformedMultistatus(reason: reason)
        }
        if delegate.duplicateCount > 0 {
            HandoffDiagnostics.emit(
                "webdav PROPFIND_DUPLICATES collapsed=\(delegate.duplicateCount)"
                    + " modifiedDiscarded=\(delegate.discardedModificationCount) entries=\(delegate.entries.count)"
            )
        }
        return delegate
    }
}

private final class BoundedInputStream: InputStream {
    private let stream: InputStream
    private let limit: Int
    private var bytesRead = 0
    private(set) var exceededLimit = false

    init(stream: InputStream, limit: Int) {
        self.stream = stream
        self.limit = max(0, limit)
        super.init(data: Data())
    }

    override func open() {
        stream.open()
    }

    override func close() {
        stream.close()
    }

    override var streamStatus: Stream.Status {
        stream.streamStatus
    }

    override var streamError: Error? {
        stream.streamError
    }

    override var hasBytesAvailable: Bool {
        stream.hasBytesAvailable
    }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        let remaining = max(0, limit - bytesRead)
        let readLimit = remaining == Int.max ? len : min(len, remaining + 1)
        guard readLimit > 0 else {
            exceededLimit = true
            return -1
        }

        let count = stream.read(buffer, maxLength: readLimit)
        if count > 0 {
            bytesRead += count
            if bytesRead > limit {
                exceededLimit = true
                return -1
            }
        }
        return count
    }
}

private final class MultistatusParserDelegate: NSObject, XMLParserDelegate {
    private let root: WebDAVRoot
    private let requestPath: String
    private let maxEntries: Int
    private let includeSelfEntry: Bool

    private(set) var entries: [WebDAVEntry] = []
    private var entryIndexes: [WebDAVEntry: Int] = [:]
    private var responseCount = 0
    private(set) var duplicateCount = 0
    private(set) var discardedModificationCount = 0
    private(set) var allResponsesHaveResourceType = true
    private(set) var limitError: TransportError?
    private(set) var policyError: TransportError?
    private(set) var documentError: TransportError?
    private(set) var firstParseErrorDescription: String?

    private var elementStack: [String] = []
    private var textBuffer: String = ""
    private var currentHref: String?
    private var currentIsCollection = false
    private var currentContentLength: Int64?
    private var currentLastModified: Date?
    private var currentETag: ETag?
    private var currentContentType: String?
    private var currentResponseStatusIsSuccess: Bool?
    private var currentHasResourceType = false

    // WebDAV sends properties before their status. Stage them until a 2xx status confirms they
    // are usable, since a response can also contain 404 properties.
    private var pendingIsCollection = false
    private var pendingHasResourceType = false
    private var pendingContentLength: Int64?
    private var pendingLastModified: Date?
    private var pendingETag: ETag?
    private var pendingContentType: String?
    private var pendingPropstatStatusIsSuccess = false

    init(root: WebDAVRoot, requestPath: String, maxEntries: Int, includeSelfEntry: Bool) {
        self.root = root
        self.requestPath = requestPath
        self.maxEntries = maxEntries
        self.includeSelfEntry = includeSelfEntry
    }

    // MARK: XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.lowercased()
        if elementStack.isEmpty, local != "multistatus" {
            documentError = .malformedMultistatus(reason: "root element is not multistatus")
            parser.abortParsing()
            return
        }
        elementStack.append(local)
        textBuffer = ""

        switch elementStack {
        case ["multistatus", "response"]:
            resetResponseState()
        case ["multistatus", "response", "propstat"]:
            resetPendingPropstatState()
        case ["multistatus", "response", "propstat", "prop", "resourcetype"]:
            pendingHasResourceType = true
        case ["multistatus", "response", "propstat", "prop", "resourcetype", "collection"]:
            pendingIsCollection = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        textBuffer += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        textBuffer = ""

        // WebDAV extension properties may contain DAV-named descendants, so a matching
        // element name alone cannot identify response metadata.
        switch elementStack {
        case ["multistatus", "response", "href"]:
            currentHref = text
        case ["multistatus", "response", "propstat", "status"]:
            pendingPropstatStatusIsSuccess = Self.statusLineIsSuccess(text)
        case ["multistatus", "response", "status"]:
            currentResponseStatusIsSuccess = Self.statusLineIsSuccess(text)
        case ["multistatus", "response", "propstat", "prop", "getcontentlength"]:
            if let length = Int64(text), length >= 0 {
                pendingContentLength = length
            } else {
                pendingContentLength = nil
            }
        case ["multistatus", "response", "propstat", "prop", "getlastmodified"]:
            pendingLastModified = HTTPDate.parse(text)
        case ["multistatus", "response", "propstat", "prop", "getetag"]:
            pendingETag = ETag(headerValue: text)
        case ["multistatus", "response", "propstat", "prop", "getcontenttype"]:
            pendingContentType = text.isEmpty ? nil : text
        case ["multistatus", "response", "propstat"]:
            commitPendingPropstatIfSuccessful()
        case ["multistatus", "response"]:
            finishCurrentResponse(parser: parser)
        default:
            break
        }

        if !elementStack.isEmpty { elementStack.removeLast() }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if firstParseErrorDescription == nil {
            firstParseErrorDescription = parseError.localizedDescription
        }
    }

    func parser(
        _ parser: XMLParser,
        resolveExternalEntityName name: String,
        systemID: String?
    ) -> Data? {
        nil
    }

    // MARK: - Helpers

    private func resetResponseState() {
        currentHref = nil
        currentIsCollection = false
        currentContentLength = nil
        currentLastModified = nil
        currentETag = nil
        currentContentType = nil
        currentResponseStatusIsSuccess = nil
        currentHasResourceType = false
        resetPendingPropstatState()
    }

    private func resetPendingPropstatState() {
        pendingIsCollection = false
        pendingHasResourceType = false
        pendingContentLength = nil
        pendingLastModified = nil
        pendingETag = nil
        pendingContentType = nil
        pendingPropstatStatusIsSuccess = false
    }

    private func commitPendingPropstatIfSuccessful() {
        defer { resetPendingPropstatState() }
        guard pendingPropstatStatusIsSuccess else { return }

        if pendingHasResourceType { currentHasResourceType = true }
        if pendingIsCollection { currentIsCollection = true }
        if let pendingContentLength { currentContentLength = pendingContentLength }
        if let pendingLastModified { currentLastModified = pendingLastModified }
        if let pendingETag { currentETag = pendingETag }
        if let pendingContentType { currentContentType = pendingContentType }
    }

    private func finishCurrentResponse(parser: XMLParser) {
        defer { resetResponseState() }

        guard let href = currentHref, !href.isEmpty, currentResponseStatusIsSuccess != false else {
            allResponsesHaveResourceType = false
            return
        }
        if !currentHasResourceType { allResponsesHaveResourceType = false }
        let resolvedPath: String
        do {
            resolvedPath = try WebDAVPathPolicy.resolve(href: href, root: root, requestPath: requestPath)
        } catch let error as TransportError {
            policyError = error
            parser.abortParsing()
            return
        } catch {
            policyError = .pathEscapesRoot
            parser.abortParsing()
            return
        }

        if !includeSelfEntry,
           WebDAVPathPolicy.isSelfEntry(resolvedPath: resolvedPath, requestPath: requestPath) {
            return
        }

        let entry = WebDAVEntry(
            resolvedPath: resolvedPath,
            isCollection: currentIsCollection,
            contentLength: currentContentLength,
            lastModified: currentLastModified,
            etag: currentETag,
            contentType: currentContentType
        )
        responseCount += 1
        if responseCount > maxEntries {
            limitError = .tooManyEntries(limit: maxEntries)
            parser.abortParsing()
            return
        }
        let key = !entry.isCollection && entry.contentLength != nil && entry.etag?.isValidStrongValidator == true
            ? WebDAVEntry(
                resolvedPath: entry.resolvedPath, isCollection: entry.isCollection,
                contentLength: entry.contentLength, lastModified: nil,
                etag: entry.etag, contentType: entry.contentType
            ) : entry
        if let index = entryIndexes[key] {
            if entries[index].lastModified != entry.lastModified {
                entries[index] = key
                discardedModificationCount += 1
            }
            duplicateCount += 1
            return
        }
        entryIndexes[key] = entries.count
        entries.append(entry)
    }

    private static func statusLineIsSuccess(_ statusLine: String) -> Bool {
        let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, let code = Int(parts[1]) else { return false }
        return (200..<300).contains(code)
    }

}
