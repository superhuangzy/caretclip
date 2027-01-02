import AppKit
import CaretClipCore

struct PreviewText {
    let document: NSAttributedString
    let searchable: String
    let isFileList: Bool

    static func matches(_ text: String, terms: [SearchQuery.Term]) async -> PreviewHighlights {
        PreviewHighlights(text, terms: terms)
    }

    /// Construct a fresh document off the main actor, then transfer ownership to TextKit.
    static func prepare(_ payload: ClipPayload, formatted: Bool, missing: IndexSet) async -> sending PreviewText {
        if case let .fileList(files) = payload {
            let text = NSMutableAttributedString()
            var statuses: [NSRange] = []
            for (index, file) in files.enumerated() {
                let unavailable = missing.contains(index)
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
                if unavailable {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attributes[.foregroundColor] = NSColor.secondaryLabelColor
                }
                text.append(NSAttributedString(string: file.displayName.clipDisplayText, attributes: attributes))
                if unavailable {
                    let status = "  " + L10n.string("panel.unavailable")
                    statuses.append(NSRange(location: text.length, length: status.utf16.count))
                    text.append(NSAttributedString(string: status, attributes: [.foregroundColor: NSColor.systemOrange]))
                }
                text.append(NSAttributedString(string: "\n\(file.path.clipDisplayText)\n\n", attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor,
                ]))
            }
            // Mask synthetic labels without shifting any subsequent UTF-16 offsets.
            let searchable = NSMutableString(string: text.string)
            for range in statuses {
                searchable.replaceCharacters(in: range, with: String(repeating: " ", count: range.length))
            }
            return PreviewText(document: text, searchable: searchable as String, isFileList: true)
        }
        let text = render(payload, formatted: formatted)
        return PreviewText(document: text, searchable: text.string, isFileList: false)
    }

    static func render(_ payload: ClipPayload, formatted: Bool) -> NSAttributedString {
        if formatted, case let .richText(_, rtf, html) = payload {
            if let rich = rtf.flatMap({ NSAttributedString(rtf: $0, documentAttributes: nil) }) ?? html.flatMap(renderHTML) {
                let text = NSMutableAttributedString(attributedString: rich)
                text.mutableString.replaceOccurrences(of: "[\u{FFFC}\u{200C}\u{200B}]", with: "", options: .regularExpression,
                                                      range: NSRange(location: 0, length: text.length))
                if text.string.unicodeScalars.allSatisfy(\.properties.isWhitespace) {
                    text.mutableString.setString(text.string.clipDisplayText)
                }
                return text
            }
        }
        return NSAttributedString(string: payload.plainText.clipDisplayText, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor,
        ])
    }

    private static func renderHTML(_ data: Data) -> NSAttributedString? {
        var spans: [(String, NSRange)] = []
        guard let string = HTMLText.parse(data, style: { tag, range in
            switch tag {
            case "b", "strong", "i", "em", "u", "s", "del", "code", "pre", "h1", "h2", "h3", "h4", "h5", "h6":
                spans.append((tag, range))
            default: break
            }
        }) else { return nil }
        let result = NSMutableAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
        ])
        for (tag, range) in spans {
            switch tag {
            case "i", "em": result.applyFontTraits(.italicFontMask, range: range)
            case "u": result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case "s", "del": result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case "code", "pre": result.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), range: range)
            default: result.applyFontTraits(.boldFontMask, range: range)
            }
        }
        return result
    }
}
