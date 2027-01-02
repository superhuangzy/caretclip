import CaretClipCore
import SwiftUI

extension SearchQuery {
    var hasSourceFilter: Bool { selectedSource != nil || sourceValue != nil }
}

struct PanelMatchText: View {
    private let text: String
    private let ranges: [NSRange]
    private let selected: Bool
    private var hasLeadingEllipsis = false
    @Environment(\.font) private var font
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(source: ClipSource, query: SearchQuery) {
        let name = source.panelName
        let ranges = source != .unknown && query.hasFreeTerms && !query.hasSourceFilter
            ? RowHighlight.sourceRanges(in: name, freeText: query.freeText) : []
        self.init(name, ranges: ranges, selected: false)
    }

    init(_ text: String, ranges: [NSRange], selected: Bool) {
        self.text = text
        self.ranges = ranges
        self.selected = selected
    }

    init(row: RowHighlight, selected: Bool) {
        self.init(row.text, ranges: row.ranges, selected: selected)
        hasLeadingEllipsis = row.hasLeadingEllipsis
    }

    var body: some View {
        if ranges.isEmpty, !hasLeadingEllipsis {
            Text(text)
        } else {
            Text(attributed(font: font ?? .body, scheme: scheme, contrast: contrast))
        }
    }

    func attributed(font: Font, scheme: ColorScheme, contrast: ColorSchemeContrast) -> AttributedString {
        var result = AttributedString(text)
        if hasLeadingEllipsis, let ellipsis = result.range(of: "…") {
            result[ellipsis].foregroundColor = selected ? Color.white.opacity(0.6) : Color.secondary
        }
        var style = AttributeContainer()
        style.font = font.weight(.semibold)
        style.foregroundColor = selected ? Color(white: 17 / 255) : Color.primary
        style.backgroundColor = selected ? Color.white.opacity(0.90) : Color.yellow.opacity(scheme == .light ? 0.35 : 0.28)
        if contrast == .increased { style.underlineStyle = Text.LineStyle.single }
        for range in ranges {
            guard let indices = Range(range, in: result) else { continue }
            result[indices].mergeAttributes(style)
        }
        return result
    }
}
