import Foundation
import libxml2.HTMLparser

enum HTMLText {
    private static let hidden: Set<String> = ["head", "script", "style", "template", "noscript"]
    private static let blocks: Set<String> = [
        "address", "article", "blockquote", "br", "div", "h1", "h2", "h3", "h4", "h5", "h6",
        "hr", "li", "p", "pre", "section", "tr",
    ]

    static func extract(_ data: Data) -> String? {
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let document = data.withUnsafeBytes {
            htmlReadMemory($0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count), nil, "UTF-8", Int32(options))
        }
        guard let document else { return nil }
        defer { xmlFreeDoc(document) }
        var text = ""
        append(xmlDocGetRootElement(document), to: &text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func append(_ first: xmlNodePtr?, to text: inout String) {
        var next = first
        while let node = next?.pointee {
            next = node.next
            if node.type == XML_TEXT_NODE, let content = node.content {
                let value = String(cString: content)
                if !text.hasSuffix("\n") || !value.allSatisfy(\.isWhitespace) { text.append(value) }
                continue
            }
            guard node.type == XML_ELEMENT_NODE else { continue }
            let name = String(cString: node.name)
            guard !hidden.contains(name) else { continue }
            let block = blocks.contains(name)
            if block, !text.hasSuffix("\n") { text.append("\n") }
            append(node.children, to: &text)
            if block, !text.hasSuffix("\n") { text.append("\n") }
        }
    }
}
