import Foundation

final class SonosXMLNode {
    let name: String
    var attributes: [String: String]
    var text = ""
    var children: [SonosXMLNode] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func child(_ name: String) -> SonosXMLNode? {
        children.first { $0.name == name }
    }

    func first(_ name: String) -> SonosXMLNode? {
        if self.name == name { return self }
        for child in children {
            if let found = child.first(name) { return found }
        }
        return nil
    }

    func childText(_ name: String) -> String? {
        guard let value = child(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

enum SonosXML {
    private static let maxXMLBytes = URLSessionSonosTransport.maxResponseBytes

    static func parse(_ data: Data) -> SonosXMLNode? {
        guard data.count <= maxXMLBytes else { return nil }
        if containsDoctype(data) { return nil }
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), !builder.rejected else { return nil }
        return builder.root
    }

    static func parse(_ string: String) -> SonosXMLNode? {
        parse(Data(string.utf8))
    }

    private static func containsDoctype(_ data: Data) -> Bool {
        if data.contains(0) { return true }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return true
        }
        return text.range(of: "<!DOCTYPE", options: .caseInsensitive) != nil
    }

    private static func localName(_ qualified: String) -> String {
        qualified.split(separator: ":").last.map(String.init) ?? qualified
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: SonosXMLNode?
        var rejected = false
        private var stack: [SonosXMLNode] = []

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            let node = SonosXMLNode(name: SonosXML.localName(elementName), attributes: attributeDict)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            rejected = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            rejected = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?, systemID: String?, notationName: String?) {
            rejected = true
            parser.abortParsing()
        }
    }
}
