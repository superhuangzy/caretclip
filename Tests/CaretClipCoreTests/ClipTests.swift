import CaretClipCore
import Foundation
import Testing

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
