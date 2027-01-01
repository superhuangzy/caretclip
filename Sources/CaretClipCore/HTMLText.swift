import Foundation
import libxml2.HTMLparser

package enum HTMLText {
    private static let hidden: Set<String> = ["head", "script", "style", "template", "noscript"]
    private static let blocks: Set<String> = [
        "address", "article", "blockquote", "br", "div", "h1", "h2", "h3", "h4", "h5", "h6",
        "hr", "li", "p", "pre", "section", "tr",
    ]

    static func extract(_ data: Data) -> String? {
        parse(data)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// TextKit can style the same offline projection without loading HTML resources.
    package static func parse(_ data: Data, style: ((String, NSRange) -> Void)? = nil) -> String? {
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let utf8: Data
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let html = String(data: data, encoding: .utf16) else { return nil }
            utf8 = Data(html.utf8)
        } else {
            utf8 = data
        }
        let document = utf8.withUnsafeBytes {
            htmlReadMemory($0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count), nil, "UTF-8", Int32(options))
        }
        guard let document else { return nil }
        defer { xmlFreeDoc(document) }
        var text = ""
        var offset = 0

        // Count each fragment once. Recounting the entire UTF-16 prefix is quadratic for multilingual HTML.
        func append(_ fragment: String) {
            text.append(fragment)
            if style != nil { offset += fragment.utf16.count }
        }

        func visit(_ first: xmlNodePtr?) {
            var next = first
            var sawCell = false
            while let node = next?.pointee {
                next = node.next
                if node.type == XML_TEXT_NODE, let content = node.content {
                    let value = String(cString: content)
                    if sawCell || text.hasSuffix("\n"), value.allSatisfy(\.isWhitespace) { continue }
                    append(value)
                    continue
                }
                guard node.type == XML_ELEMENT_NODE else { continue }
                let name = String(cString: node.name)
                guard !hidden.contains(name) else { continue }
                if name == "td" || name == "th" {
                    if sawCell { append("\t") }
                    sawCell = true
                }
                let block = blocks.contains(name)
                if block, !text.hasSuffix("\n") { append("\n") }
                let start = offset
                visit(node.children)
                style?(name, NSRange(location: start, length: offset - start))
                if block, !text.hasSuffix("\n") { append("\n") }
            }
        }
        visit(xmlDocGetRootElement(document))
        return text
    }
}
