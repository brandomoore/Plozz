import Foundation

/// Minimal XML tree for Sonos SOAP / device-description documents.
/// Element names are stored without their namespace prefix.
final class SonosXMLNode {
    let name: String
    var attributes: [String: String]
    var text = ""
    var children: [SonosXMLNode] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    /// First direct child called `name`.
    func child(_ name: String) -> SonosXMLNode? {
        children.first { $0.name == name }
    }

    /// First descendant (depth-first, including self) called `name`.
    func first(_ name: String) -> SonosXMLNode? {
        if self.name == name { return self }
        for child in children {
            if let found = child.first(name) { return found }
        }
        return nil
    }

    /// Trimmed text of the direct child called `name`.
    func childText(_ name: String) -> String? {
        guard let value = child(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

enum SonosXML {
    static func parse(_ data: Data) -> SonosXMLNode? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return nil }
        return builder.root
    }

    static func parse(_ string: String) -> SonosXMLNode? {
        parse(Data(string.utf8))
    }

    private static func localName(_ qualified: String) -> String {
        qualified.split(separator: ":").last.map(String.init) ?? qualified
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: SonosXMLNode?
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
    }
}
