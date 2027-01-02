import Foundation
import os

enum Pinyin {
    /// Captures and migrations share one tokenizer. CFStringTokenizer retains its last input.
    private static let tokenizer = OSAllocatedUnfairLock(uncheckedState: CFStringTokenizerCreate(
        nil, "" as CFString, CFRange(), kCFStringTokenizerUnitWord | kCFStringTokenizerAttributeLatinTranscription,
        Locale(identifier: "zh_CN") as CFLocale
    ))

    struct Index {
        var full = ""
        var initials = ""
        var fullRanges: [NSRange?] = []
        var initialRanges: [NSRange?] = []
    }

    static func index(_ text: String, trackingRanges: Bool = false) -> Index {
        guard text.unicodeScalars.contains(where: \.properties.isIdeographic) else { return Index() }
        return tokenizer.withLock { tokenizer in
            guard let tokenizer else { return Index() }
            CFStringTokenizerSetString(tokenizer, text as CFString, CFRange(location: 0, length: text.utf16.count))
            defer { CFStringTokenizerSetString(tokenizer, "" as CFString, CFRange()) }
            var index = Index()
            var alternatives = ""
            while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
                let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                let word = (text as NSString).substring(with: NSRange(location: range.location, length: range.length))
                guard word.unicodeScalars.contains(where: \.properties.isIdeographic),
                      let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String
                else { continue }
                let spelling = fold(latin).filter { $0.isASCII && $0.isLetter }
                let bytes = Array(spelling.utf8)
                guard !bytes.isEmpty else { continue }
                let starts = split(bytes, into: word.count)
                let letters = String(decoding: starts.map { bytes[$0] }, as: UTF8.self)
                index.full += spelling
                index.initials += letters
                if trackingRanges {
                    var offset = range.location
                    let aligned = starts.count == word.count
                    for (i, character) in zip(starts.indices, word) {
                        let end = i + 1 < starts.count ? starts[i + 1] : bytes.count
                        let length = character.utf16.count
                        let mapped = aligned && character.unicodeScalars.contains(where: \.properties.isIdeographic)
                            ? NSRange(location: offset, length: length) : nil
                        index.initialRanges.append(mapped)
                        index.fullRanges.append(contentsOf: repeatElement(mapped, count: end - starts[i]))
                        offset += length
                    }
                }
                if let options = isolated[word], letters.count == 1, let other = options.first(where: { $0 != letters.first }) {
                    alternatives.append(other)
                } else { alternatives += letters }
            }
            // Two aligned tracks let each syllable match either reading, using a single position.
            if index.initials != alternatives { index.initials += "|" + alternatives }
            return index
        }
    }

    static var polyphonePattern: String { "*[" + isolated.keys.joined() + "]*" }

    static func fold(_ text: String) -> String {
        let vowels = text.lowercased().decomposedStringWithCanonicalMapping.replacingOccurrences(of: "u\u{308}", with: "v", options: .literal)
        return vowels.folding(options: .diacriticInsensitive, locale: nil)
    }

    /// Prefer the longest legal syllable, but only if the suffix still fits exactly N characters.
    private static func split(_ letters: [UInt8], into count: Int) -> [Int] {
        guard count > 1 else { return [0] }
        var starts: [Int] = []
        var attempted: Set<Int> = []
        func visit(_ start: Int, remaining: Int) -> Bool {
            let length = letters.count - start
            if remaining == 0 { return length == 0 }
            guard length >= remaining, length <= remaining * 6,
                  attempted.insert(start * (count + 1) + remaining).inserted else { return false }
            let longest = min(6, length - remaining + 1)
            for end in stride(from: start + longest, through: start + 1, by: -1) {
                guard syllables.contains(String(decoding: letters[start ..< end], as: UTF8.self)) else { continue }
                starts.append(start)
                if visit(end, remaining: remaining - 1) { return true }
                starts.removeLast()
            }
            return false
        }
        return visit(0, remaining: count) ? starts : [0]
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
