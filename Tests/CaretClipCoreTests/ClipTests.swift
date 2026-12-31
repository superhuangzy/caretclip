import CaretClipCore
import Foundation
import Testing

@Test func repeatedCopyAndReuseKeepPinAndFirstCopy() {
    let initial = Date(timeIntervalSince1970: 100)
    let pin = initial.addingTimeInterval(1)
    let repeated = pin.addingTimeInterval(1)
    let paste = repeated.addingTimeInterval(1)
    let capture = CapturedClip(payload: .plainText("Hello"), source: .unknown, copiedAt: initial)
    var clip = capture.clip
    clip.pinnedAt = pin
    clip.recordCopy(at: repeated)
    clip.recordPaste(at: paste, moveToTop: false)
    #expect(clip.id == capture.clip.id)
    #expect(clip.firstCopiedAt == initial)
    #expect(clip.pinnedAt == pin)
    #expect(clip.copyCount == 2)
    #expect(clip.pasteCount == 1)
    #expect(clip.lastActivityAt == repeated)
    clip.recordPaste(at: paste)
    #expect(clip.lastActivityAt == paste)
    #expect(clip.pinnedAt == pin)
    #expect(clip.pasteCount == 2)
}

@Test func fingerprintUsesKindAndOrderedComponentLengths() {
    let text = ClipPayload.plainText("abc")
    let rich = ClipPayload.richText(plainText: "abc", rtf: Data("d".utf8), html: nil)
    let split = ClipPayload.richText(plainText: "ab", rtf: Data("cd".utf8), html: nil)
    let html = ClipPayload.richText(plainText: "abc", rtf: nil, html: Data("d".utf8))
    let signatures = [text, rich, split, html].map(ContentFingerprint.compute)
    #expect(Set(signatures).count == 4)
    #expect(signatures.first == "640105c0f48fa9b6ba1546c67b2c7d101eff85ba0671c5942c9fc57edee5b34b")
    let capture = CapturedClip(payload: rich, source: .unknown, copiedAt: .distantPast)
    #expect(capture.clip.kind == .richText)
    #expect(capture.clip.totalPayloadBytes == 4)
    #expect(capture.clip.contentFingerprint == signatures[1])
    #expect(rich.components.map(\.role) == [.plainText, .rtf])
}

@Test func defaultRetentionKeepsOneThousandClipsWithOneGiBAndNoExpiry() {
    let policy = RetentionPolicy()
    #expect(policy.countLimit == 1000)
    #expect(policy.retentionDays == nil)
    #expect(policy.byteLimit == 1_073_741_824)
}
