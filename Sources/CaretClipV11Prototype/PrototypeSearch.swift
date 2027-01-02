import AppKit
import CaretClipCore
import Foundation
import os
import SwiftUI

// MARK: - Query Parser (`app:` + Free Terms, #38)

struct ParsedV11Query: Equatable {
    let raw: String
    let freeTerms: [String]
    let appValue: String?
    let appHasEmptyValue: Bool
    let appRawSpan: Range<String.Index>?
}

enum V11QueryParser {
    static func parse(_ input: String) -> ParsedV11Query {
        var freeTerms: [String] = []
        var lastAppValue: String?
        var lastAppEmpty = false
        var lastAppSpan: Range<String.Index>?

        var i = input.startIndex
        while i < input.endIndex {
            while i < input.endIndex, input[i].isWhitespace {
                i = input.index(after: i)
            }
            guard i < input.endIndex else { break }

            let tokenStart = i
            let remaining = input[i...]
            if remaining.lowercased().hasPrefix("app:") {
                let afterColon = input.index(i, offsetBy: 4)
                if afterColon < input.endIndex, input[afterColon] == "\"" {
                    var cursor = input.index(after: afterColon)
                    let valueStart = cursor
                    while cursor < input.endIndex, input[cursor] != "\"" {
                        cursor = input.index(after: cursor)
                    }
                    let value = String(input[valueStart ..< cursor]).trimmingCharacters(in: .whitespaces)
                    let end = cursor < input.endIndex ? input.index(after: cursor) : cursor
                    lastAppSpan = tokenStart ..< end
                    if value.isEmpty {
                        lastAppEmpty = true
                        lastAppValue = nil
                    } else {
                        lastAppEmpty = false
                        lastAppValue = value
                    }
                    i = end
                    continue
                } else {
                    var cursor = afterColon
                    while cursor < input.endIndex, !input[cursor].isWhitespace {
                        cursor = input.index(after: cursor)
                    }
                    let value = String(input[afterColon ..< cursor])
                    lastAppSpan = tokenStart ..< cursor
                    if value.isEmpty {
                        lastAppEmpty = true
                        lastAppValue = nil
                    } else {
                        lastAppEmpty = false
                        lastAppValue = value
                    }
                    i = cursor
                    continue
                }
            }

            var cursor = i
            while cursor < input.endIndex, !input[cursor].isWhitespace {
                cursor = input.index(after: cursor)
            }
            let word = String(input[tokenStart ..< cursor])
            if !word.isEmpty { freeTerms.append(word) }
            i = cursor
        }

        return ParsedV11Query(
            raw: input,
            freeTerms: freeTerms,
            appValue: lastAppValue,
            appHasEmptyValue: lastAppEmpty,
            appRawSpan: lastAppSpan
        )
    }

    static func removingAppFilter(from input: String) -> String? {
        var result: [String] = []
        var i = input.startIndex
        var changed = false
        while i < input.endIndex {
            while i < input.endIndex, input[i].isWhitespace {
                i = input.index(after: i)
            }
            guard i < input.endIndex else { break }
            let remaining = input[i...]
            if remaining.lowercased().hasPrefix("app:") {
                changed = true
                let afterColon = input.index(i, offsetBy: 4)
                if afterColon < input.endIndex, input[afterColon] == "\"" {
                    var cursor = input.index(after: afterColon)
                    while cursor < input.endIndex, input[cursor] != "\"" {
                        cursor = input.index(after: cursor)
                    }
                    i = cursor < input.endIndex ? input.index(after: cursor) : cursor
                } else {
                    var cursor = afterColon
                    while cursor < input.endIndex, !input[cursor].isWhitespace {
                        cursor = input.index(after: cursor)
                    }
                    i = cursor
                }
            } else {
                let start = i
                while i < input.endIndex, !input[i].isWhitespace {
                    i = input.index(after: i)
                }
                result.append(String(input[start ..< i]))
            }
        }
        return changed ? result.joined(separator: " ") : nil
    }
}

// MARK: - Pinyin Tokenizer & Polyphone Aligner (mirrors CaretClipCore/Pinyin.swift)

enum PrototypePinyin {
    private static let tokenizer = OSAllocatedUnfairLock(uncheckedState: CFStringTokenizerCreate(
        nil, "" as CFString, CFRange(), kCFStringTokenizerUnitWord | kCFStringTokenizerAttributeLatinTranscription,
        Locale(identifier: "zh_CN") as CFLocale
    ))

    struct SyllableSpan {
        let range: Range<String.Index>
        let full: String
        let primaryInitial: Character
        let alternateInitial: Character?
    }

    static func index(_ text: String) -> (full: String, initials: String) {
        let spans = spans(in: text)
        let full = spans.map(\.full).joined()
        let primary = String(spans.map(\.primaryInitial))
        let alt = String(spans.map { $0.alternateInitial ?? $0.primaryInitial })
        return (full, primary == alt ? primary : primary + "|" + alt)
    }

    static func spans(in text: String) -> [SyllableSpan] {
        guard text.unicodeScalars.contains(where: \.properties.isIdeographic) else { return [] }
        return tokenizer.withLock { tokenizer in
            guard let tokenizer else { return [] }
            let ns = text as NSString
            CFStringTokenizerSetString(tokenizer, text as CFString, CFRange(location: 0, length: ns.length))
            defer { CFStringTokenizerSetString(tokenizer, "" as CFString, CFRange()) }
            var output: [SyllableSpan] = []
            while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
                let cfRange = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                let nsRange = NSRange(location: cfRange.location, length: cfRange.length)
                guard let swiftRange = Range(nsRange, in: text) else { continue }
                let word = String(text[swiftRange])
                guard word.unicodeScalars.contains(where: \.properties.isIdeographic),
                      let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
                else { continue }
                let spelling = fold(latin).filter { $0.isASCII && $0.isLetter }
                guard !spelling.isEmpty else { continue }
                let chars = Array(word)
                let splitSyllables = splitSyllables(spelling, into: chars.count)
                var charIndex = swiftRange.lowerBound
                for (offset, ch) in chars.enumerated() {
                    let nextIndex = text.index(after: charIndex)
                    let syl = offset < splitSyllables.count ? splitSyllables[offset] : String(spelling.prefix(1))
                    let primary = syl.first ?? "a"
                    let key = String(ch)
                    var alt: Character?
                    if let options = isolated[key], let other = options.first(where: { $0 != primary }) {
                        alt = other
                    }
                    output.append(SyllableSpan(range: charIndex ..< nextIndex, full: syl, primaryInitial: primary, alternateInitial: alt))
                    charIndex = nextIndex
                }
            }
            return output
        }
    }

    static func fold(_ text: String) -> String {
        let vowels = text.lowercased().decomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "u\u{308}", with: "v", options: .literal)
        return vowels.folding(options: .diacriticInsensitive, locale: nil)
    }

    private static func splitSyllables(_ spelling: String, into count: Int) -> [String] {
        guard count > 1 else { return [spelling] }
        let letters = Array(spelling.utf8)
        var result: [String] = []
        var attempted: Set<Int> = []
        func visit(_ start: Int, remaining: Int) -> Bool {
            let length = letters.count - start
            if remaining == 0 { return length == 0 }
            guard length >= remaining, length <= remaining * 6,
                  attempted.insert(start * (count + 1) + remaining).inserted else { return false }
            let longest = min(6, length - remaining + 1)
            for end in stride(from: start + longest, through: start + 1, by: -1) {
                let candidate = String(decoding: letters[start ..< end], as: UTF8.self)
                guard syllables.contains(candidate) else { continue }
                result.append(candidate)
                if visit(end, remaining: remaining - 1) { return true }
                result.removeLast()
            }
            return false
        }
        return visit(0, remaining: count) ? result : Array(repeating: String(spelling.prefix(1)), count: count)
    }

    private static let isolated = [
        "单": "ds", "曾": "cz", "解": "jx", "长": "cz", "重": "zc", "行": "xh", "调": "td", "乐": "ly", "校": "xj", "藏": "cz",
        "参": "cs", "查": "cz", "朝": "cz", "传": "cz", "便": "bp", "会": "hk", "区": "qo", "仇": "cq", "沈": "sc", "秘": "mb",
        "给": "gj", "畜": "cx", "蔚": "wy", "率": "sl", "说": "sy", "石": "sd", "省": "sx", "识": "sz", "厦": "xs", "颈": "jg",
        "折": "zs", "车": "cj", "强": "qj", "匙": "cs", "尉": "wy", "万": "wm", "茄": "qj", "系": "xj", "桧": "gh", "叶": "yx",
        "铅": "qy", "卡": "kq", "壳": "kq", "降": "jx", "弄": "nl", "盛": "sc", "恶": "ew", "宿": "sx", "乘": "cs", "弹": "dt",
    ]

    private static let syllables = Set("""
    a ai an ang ao ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu
    ca cai can cang cao ce cen ceng cha chai chan chang chao che chen cheng chi chong chou chu chua chuai chuan chuang chui chun chuo
    ci cong cou cu cuan cui cun cuo da dai dan dang dao de dei den deng di dia dian diao die ding diu dong dou du duan dui dun duo
    e ei en eng er fa fan fang fei fen feng fo fou fu ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo
    ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo
    ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo
    la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu lo long lou lu luan lun luo lv lve
    ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu
    na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nuo nv nve
    o ou pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu
    qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun ran rang rao re ren reng ri rong rou ru rua ruan rui run ruo
    sa sai san sang sao se sen seng sha shai shan shang shao she shei shen sheng shi shou shu shua shuai shuan shuang shui shun shuo
    si song sou su suan sui sun suo ta tai tan tang tao te teng ti tian tiao tie ting tong tou tu tuan tui tun tuo
    wa wai wan wang wei wen weng wo wu xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun
    ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun za zai zan zang zao ze zei zen zeng
    zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo zi zong zou zu zuan zui zun zuo
    """.split(whereSeparator: \.isWhitespace).map(String.init))
}

// MARK: - Search Engine (#38 + #39 semantics)

enum V11SearchEngine {
    static func matchesSource(clip: PrototypeClip, appValue: String?, capsule: SourceFilterTarget?) -> Bool {
        if let appValue, !appValue.isEmpty {
            let needle = PrototypePinyin.fold(appValue)
            if clip.source == .unknown {
                return "unknown".contains(needle) || "未知".contains(appValue) || "未知来源".contains(appValue) || "wz".contains(needle)
            }
            if case let .application(bundleID, displayName) = clip.source {
                let foldedName = displayName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                let foldedNeedle = appValue.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                if foldedName.contains(foldedNeedle) { return true }
                if bundleID.folding(options: .caseInsensitive, locale: nil).contains(foldedNeedle) { return true }
                if !clip.sourcePinyinFull.isEmpty, clip.sourcePinyinFull.contains(needle) { return true }
                if !clip.sourcePinyinInitials.isEmpty {
                    let tracks = clip.sourcePinyinInitials.split(separator: "|")
                    if tracks.contains(where: { $0.contains(needle) }) { return true }
                }
                return false
            }
        }
        if let capsule {
            return capsule.matches(clip.source)
        }
        return true
    }

    static func search(
        clips: [PrototypeClip],
        parsed: ParsedV11Query,
        capsule: SourceFilterTarget?,
        filter: ClipFilter
    ) -> (hits: [PrototypeMatch], counts: [ClipFilter: Int]) {
        let sourceActive = capsule != nil || (parsed.appValue?.isEmpty == false)
        var counts: [ClipFilter: Int] = [.all: 0, .text: 0, .images: 0, .files: 0, .pinned: 0]
        var scored: [(match: PrototypeMatch, clip: PrototypeClip)] = []

        for clip in clips {
            guard matchesSource(clip: clip, appValue: parsed.appValue, capsule: capsule) else { continue }
            let channel: PrototypeMatch.Channel?
            let score: Int
            if parsed.freeTerms.isEmpty {
                channel = nil
                score = 0
            } else {
                guard let evaluated = evaluate(clip: clip, terms: parsed.freeTerms, suppressSource: sourceActive) else { continue }
                channel = evaluated.channel
                score = evaluated.score
            }

            counts[.all, default: 0] += 1
            counts[clip.category, default: 0] += 1
            if clip.isPinned { counts[.pinned, default: 0] += 1 }

            let passesFilter: Bool = switch filter {
            case .all: true
            case .pinned: clip.isPinned
            default: clip.category == filter
            }
            guard passesFilter else { continue }
            scored.append((PrototypeMatch(id: clip.id, kind: clip.kind, isPinned: clip.isPinned, channel: channel, score: score), clip))
        }

        let sorted: [PrototypeMatch]
        if parsed.freeTerms.isEmpty {
            sorted = scored.sorted { lhs, rhs in
                if lhs.clip.isPinned != rhs.clip.isPinned { return lhs.clip.isPinned }
                return lhs.clip.lastActivityAt > rhs.clip.lastActivityAt
            }.map(\.match)
        } else {
            sorted = scored.sorted { lhs, rhs in
                if lhs.match.score != rhs.match.score { return lhs.match.score > rhs.match.score }
                return lhs.clip.lastActivityAt > rhs.clip.lastActivityAt
            }.map(\.match)
        }
        return (sorted, counts)
    }

    private static func evaluate(
        clip: PrototypeClip,
        terms: [String],
        suppressSource: Bool
    ) -> (channel: PrototypeMatch.Channel, score: Int)? {
        var worstChannel: PrototypeMatch.Channel = .exact
        var totalScore = clip.isPinned ? 40 : 0

        let display = clip.displaySummary
        let fullText = clip.fullPlainText.clipDisplayText
        let pathsJoined = clip.fileSnapshots.map(\.path).joined(separator: "\n")

        for term in terms {
            let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            let pinyinNeedle = PrototypePinyin.fold(term)
            guard !folded.isEmpty else { continue }

            if display.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                totalScore += 600
            } else if fullText.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                totalScore += 520
            } else if clip.kind == .fileList, pathsJoined.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                totalScore += 450
                worstChannel = worst(worstChannel, .path)
            } else if !clip.pinyinFull.isEmpty, clip.pinyinFull.contains(pinyinNeedle) {
                totalScore += 420
                worstChannel = worst(worstChannel, .pinyin)
            } else if !clip.pinyinInitials.isEmpty, matchesInitials(pinyinNeedle, in: clip.pinyinInitials) {
                totalScore += 390
                worstChannel = worst(worstChannel, .initials)
            } else if folded.count > 1, !HighlightAligner.fuzzyRanges(of: term, in: display).isEmpty {
                totalScore += 320
                worstChannel = worst(worstChannel, .fuzzy)
            } else if !suppressSource, matchesSourceTerm(term, clip: clip) {
                totalScore += 200
                worstChannel = worst(worstChannel, .source)
            } else {
                return nil
            }
        }
        return (worstChannel, totalScore)
    }

    private static func matchesInitials(_ needle: String, in indexed: String) -> Bool {
        guard !needle.isEmpty else { return false }
        let parts = indexed.split(separator: "|")
        if parts.count == 2 {
            let a = Array(parts[0])
            let b = Array(parts[1])
            let n = Array(needle)
            guard n.count <= a.count else { return false }
            for start in 0 ... (a.count - n.count) {
                var ok = true
                for k in 0 ..< n.count where a[start + k] != n[k] && b[start + k] != n[k] {
                    ok = false
                    break
                }
                if ok { return true }
            }
            return false
        }
        return indexed.contains(needle)
    }

    private static func matchesSourceTerm(_ term: String, clip: PrototypeClip) -> Bool {
        let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let py = PrototypePinyin.fold(term)
        if clip.sourceName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(folded) { return true }
        if case let .application(bundleID, _) = clip.source,
           bundleID.folding(options: .caseInsensitive, locale: nil).contains(folded) { return true }
        if !clip.sourcePinyinFull.isEmpty, clip.sourcePinyinFull.contains(py) { return true }
        if !clip.sourcePinyinInitials.isEmpty, matchesInitials(py, in: clip.sourcePinyinInitials) { return true }
        return false
    }

    private static func worst(_ a: PrototypeMatch.Channel, _ b: PrototypeMatch.Channel) -> PrototypeMatch.Channel {
        func rank(_ c: PrototypeMatch.Channel) -> Int {
            switch c {
            case .exact: 0
            case .pinyin: 1
            case .initials: 2
            case .fuzzy: 3
            case .path: 4
            case .source: 5
            }
        }
        return rank(a) >= rank(b) ? a : b
    }
}

// MARK: - Display-Layer Highlight Alignment & Snippet Window (#39)

struct RowHighlightPresentation {
    let text: String
    let hasLeadingEllipsis: Bool
    let ranges: [Range<String.Index>]
    let truncationMode: Text.TruncationMode
    let showPathBadge: Bool
    let sourceBadgeText: String?
    let sourceBadgeRanges: [Range<String.Index>]
    let fallbackChannelBadge: String?
}

enum HighlightAligner {
    static func visualWeight(of ch: Character) -> Int {
        for scalar in ch.unicodeScalars {
            if scalar.properties.isIdeographic || scalar.properties.isEmojiPresentation || scalar.value >= 0x2E80 {
                return 2
            }
        }
        return 1
    }

    static func visualWidth(of str: Substring) -> Int {
        str.reduce(0) { $0 + visualWeight(of: $1) }
    }

    static func exactRanges(of term: String, in text: String, cap: Int = 1_000) -> ([Range<String.Index>], Bool) {
        guard !term.isEmpty else { return ([], false) }
        var ranges: [Range<String.Index>] = []
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: cursor ..< text.endIndex)
        {
            if ranges.count >= cap { return (ranges, true) }
            ranges.append(range)
            cursor = range.upperBound > cursor ? range.upperBound : text.index(after: cursor)
        }
        return (ranges, false)
    }

    static func fuzzyRanges(of term: String, in text: String) -> [Range<String.Index>] {
        let needle = Array(term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
        guard needle.count > 1 else { return [] }
        var ranges: [Range<String.Index>] = []
        var nIdx = 0
        var idx = text.startIndex
        while idx < text.endIndex, nIdx < needle.count {
            let next = text.index(after: idx)
            let foldedChar = String(text[idx ..< next]).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            if let first = foldedChar.first, first == needle[nIdx] {
                ranges.append(idx ..< next)
                nIdx += 1
            }
            idx = next
        }
        guard nIdx == needle.count else { return [] }
        return merge(ranges)
    }

    static func pinyinRanges(of term: String, in text: String) -> [Range<String.Index>] {
        let needle = PrototypePinyin.fold(term).filter { $0.isASCII && $0.isLetter }
        guard !needle.isEmpty else { return [] }
        let spans = PrototypePinyin.spans(in: text)
        guard !spans.isEmpty else { return [] }

        // 1. Full pinyin match mapped back to exact Chinese characters (skipping non-CJK).
        var joined = ""
        var charOwner: [Int] = []
        for (i, span) in spans.enumerated() {
            joined += span.full
            charOwner.append(contentsOf: repeatElement(i, count: span.full.count))
        }
        if let hit = joined.range(of: needle) {
            let lo = joined.distance(from: joined.startIndex, to: hit.lowerBound)
            let hi = joined.distance(from: joined.startIndex, to: hit.upperBound) - 1
            if lo <= hi, hi < charOwner.count {
                let firstSpan = charOwner[lo]
                let lastSpan = charOwner[hi]
                return merge((firstSpan ... lastSpan).map { spans[$0].range })
            }
        }

        // 2. Initials match (supports dual polyphone tracks).
        let needleChars = Array(needle)
        guard needleChars.count <= spans.count else { return [] }
        for start in 0 ... (spans.count - needleChars.count) {
            var ok = true
            for k in 0 ..< needleChars.count {
                let sp = spans[start + k]
                if sp.primaryInitial != needleChars[k], sp.alternateInitial != needleChars[k] {
                    ok = false
                    break
                }
            }
            if ok {
                return merge((start ..< (start + needleChars.count)).map { spans[$0].range })
            }
        }
        return []
    }

    static func alignTerm(_ term: String, in text: String, cap: Int = 1_000) -> ([Range<String.Index>], Bool) {
        let (exact, capped) = exactRanges(of: term, in: text, cap: cap)
        if !exact.isEmpty { return (exact, capped) }
        let fuzzy = fuzzyRanges(of: term, in: text)
        if !fuzzy.isEmpty { return (fuzzy, false) }
        let py = pinyinRanges(of: term, in: text)
        return (py, false)
    }

    static func alignAll(terms: [String], in text: String, allowPrefixFallbackOnly: Bool = false, cap: Int = 1_000) -> ([Range<String.Index>], Bool) {
        var collected: [Range<String.Index>] = []
        var anyCapped = false
        for term in terms where !term.isEmpty {
            let (exact, capped) = exactRanges(of: term, in: text, cap: cap)
            if capped { anyCapped = true }
            if !exact.isEmpty {
                collected.append(contentsOf: exact)
                continue
            }
            let scopeText: String
            if allowPrefixFallbackOnly {
                scopeText = String(text.prefix(256))
            } else {
                scopeText = text
            }
            let fuzzy = fuzzyRanges(of: term, in: scopeText)
            if !fuzzy.isEmpty {
                collected.append(contentsOf: fuzzy.compactMap { remap($0, from: scopeText, to: text) })
                continue
            }
            let py = pinyinRanges(of: term, in: scopeText)
            if !py.isEmpty {
                collected.append(contentsOf: py.compactMap { remap($0, from: scopeText, to: text) })
            }
        }
        let merged = merge(collected)
        if merged.count > cap {
            return (Array(merged.prefix(cap)), true)
        }
        return (merged, anyCapped)
    }

    private static func remap(_ r: Range<String.Index>, from sub: String, to full: String) -> Range<String.Index>? {
        let lo = sub.distance(from: sub.startIndex, to: r.lowerBound)
        let hi = sub.distance(from: sub.startIndex, to: r.upperBound)
        guard let a = full.index(full.startIndex, offsetBy: lo, limitedBy: full.endIndex),
              let b = full.index(full.startIndex, offsetBy: hi, limitedBy: full.endIndex) else { return nil }
        return a ..< b
    }

    static func merge(_ ranges: [Range<String.Index>]) -> [Range<String.Index>] {
        let sorted = ranges.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        var out: [Range<String.Index>] = []
        for r in sorted {
            if let last = out.last, r.lowerBound <= last.upperBound {
                out[out.count - 1] = last.lowerBound ..< max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Build single-line row presentation following #39 rules (clipDisplayText -> collapse -> visual-weight window -> simplify badge).
    static func buildRowPresentation(clip: PrototypeClip, match: PrototypeMatch, freeTerms: [String]) -> RowHighlightPresentation {
        let summary = clip.displaySummary
        guard !freeTerms.isEmpty else {
            return RowHighlightPresentation(
                text: summary,
                hasLeadingEllipsis: false,
                ranges: [],
                truncationMode: .middle,
                showPathBadge: false,
                sourceBadgeText: nil,
                sourceBadgeRanges: [],
                fallbackChannelBadge: nil
            )
        }

        // 1. Source highlight check
        let sourceName = clip.sourceName
        let (sourceHits, _) = alignAll(terms: freeTerms, in: sourceName)
        let showSourceBadge = (match.channel == .source) && !sourceHits.isEmpty

        // 2. Path highlight check for FileList
        if clip.kind == .fileList, match.channel == .path {
            for snap in clip.fileSnapshots {
                let cleanPath = snap.path.clipDisplayText
                let (pathRanges, _) = alignAll(terms: freeTerms, in: cleanPath)
                if !pathRanges.isEmpty {
                    let win = makeSnippetWindow(in: cleanPath, freeTerms: freeTerms)
                    return RowHighlightPresentation(
                        text: win.text,
                        hasLeadingEllipsis: win.hasLeadingEllipsis,
                        ranges: win.ranges,
                        truncationMode: .tail,
                        showPathBadge: true,
                        sourceBadgeText: nil,
                        sourceBadgeRanges: [],
                        fallbackChannelBadge: nil
                    )
                }
            }
        }

        // 3. Summary alignment first; if empty and fullPlainText has deep match, slice around deep match!
        let (summaryHits, _) = alignAll(terms: freeTerms, in: summary)
        if !summaryHits.isEmpty {
            let win = makeSnippetWindow(in: summary, freeTerms: freeTerms)
            return RowHighlightPresentation(
                text: win.text,
                hasLeadingEllipsis: win.hasLeadingEllipsis,
                ranges: win.ranges,
                truncationMode: .tail,
                showPathBadge: false,
                sourceBadgeText: showSourceBadge ? sourceName : nil,
                sourceBadgeRanges: showSourceBadge ? sourceHits : [],
                fallbackChannelBadge: nil
            )
        }

        // Deep Tier-2 lazy-like slice from fullPlainText
        let cleanFull = clip.fullPlainText.clipDisplayText
        if !cleanFull.isEmpty {
            let (deepHits, _) = alignAll(terms: freeTerms, in: cleanFull)
            if let firstDeep = deepHits.first {
                // Local slice ±256 chars around hit before collapsing newlines (per #39)
                let sliceStart = cleanFull.index(firstDeep.lowerBound, offsetBy: -180, limitedBy: cleanFull.startIndex) ?? cleanFull.startIndex
                let sliceEnd = cleanFull.index(firstDeep.upperBound, offsetBy: 180, limitedBy: cleanFull.endIndex) ?? cleanFull.endIndex
                let collapsed = String(cleanFull[sliceStart ..< sliceEnd])
                    .split(whereSeparator: \.isNewline)
                    .joined(separator: " ")
                let win = makeSnippetWindow(in: collapsed, freeTerms: freeTerms, forceLeadingEllipsis: sliceStart > cleanFull.startIndex)
                return RowHighlightPresentation(
                    text: win.text,
                    hasLeadingEllipsis: win.hasLeadingEllipsis,
                    ranges: win.ranges,
                    truncationMode: .tail,
                    showPathBadge: false,
                    sourceBadgeText: showSourceBadge ? sourceName : nil,
                    sourceBadgeRanges: showSourceBadge ? sourceHits : [],
                    fallbackChannelBadge: nil
                )
            }
        }

        // Source-only or fallback channel badge
        if match.channel == .source {
            return RowHighlightPresentation(
                text: summary,
                hasLeadingEllipsis: false,
                ranges: [],
                truncationMode: .middle,
                showPathBadge: false,
                sourceBadgeText: sourceName,
                sourceBadgeRanges: sourceHits,
                fallbackChannelBadge: nil
            )
        }
        return RowHighlightPresentation(
            text: summary,
            hasLeadingEllipsis: false,
            ranges: [],
            truncationMode: .middle,
            showPathBadge: false,
            sourceBadgeText: nil,
            sourceBadgeRanges: [],
            fallbackChannelBadge: match.channel?.fallbackLabel
        )
    }

    private static func makeSnippetWindow(
        in text: String,
        freeTerms: [String],
        forceLeadingEllipsis: Bool = false
    ) -> (text: String, hasLeadingEllipsis: Bool, ranges: [Range<String.Index>]) {
        // Collect per-term hit anchors to pick best multi-term coverage window within 36 visual units (#39)
        var perTermHits: [[Range<String.Index>]] = []
        var allRanges: [Range<String.Index>] = []
        for term in freeTerms {
            let (r, _) = alignTerm(term, in: text, cap: 64)
            if !r.isEmpty {
                perTermHits.append(r)
                allRanges.append(contentsOf: r)
            }
        }
        let merged = merge(allRanges)
        guard let earliest = merged.first else {
            return (text, forceLeadingEllipsis, [])
        }

        // Pick anchor that maximizes distinct terms covered inside ~36 visual units
        var bestAnchor = earliest.lowerBound
        var bestCoverage = 1
        if perTermHits.count > 1 {
            for candidate in merged {
                let start = candidate.lowerBound
                var units = 0
                var end = start
                while end < text.endIndex, units < 36 {
                    units += visualWeight(of: text[end])
                    end = text.index(after: end)
                }
                let coverage = perTermHits.filter { termHits in
                    termHits.contains { $0.lowerBound >= start && $0.lowerBound < end }
                }.count
                if coverage > bestCoverage {
                    bestCoverage = coverage
                    bestAnchor = start
                }
            }
        }

        let prefixWidth = visualWidth(of: text[text.startIndex ..< bestAnchor])
        // Safe head zone <= 30 visual units: keep original prefix without re-windowing (#39)
        if !forceLeadingEllipsis, prefixWidth <= 30 {
            return (text, false, merged)
        }

        // Backtrack 10..14 visual units from anchor, snapping to whitespace/punctuation if possible
        var start = bestAnchor
        var backUnits = 0
        var snapped: String.Index?
        while start > text.startIndex, backUnits < 14 {
            let prev = text.index(before: start)
            let ch = text[prev]
            backUnits += visualWeight(of: ch)
            start = prev
            if backUnits >= 10, ch.isWhitespace || ch.isPunctuation {
                snapped = text.index(after: prev)
            }
        }
        let windowStart = snapped ?? start
        let sliced = String(text[windowStart...])
        let (realigned, _) = alignAll(terms: freeTerms, in: sliced)
        return (sliced, windowStart > text.startIndex || forceLeadingEllipsis, realigned)
    }

    static func nsRanges(from ranges: [Range<String.Index>], in text: String) -> [NSRange] {
        ranges.map { NSRange($0, in: text) }
    }
}
