import AppKit
import ImageIO
import UniformTypeIdentifiers

func png(_ svg: String, pixels: Int) throws -> Data {
    let data = NSMutableData()
    guard let image = NSImage(data: Data(svg.utf8)),
          let context = CGContext(
              data: nil,
              width: pixels,
              height: pixels,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ),
          let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileReadCorruptFile) }

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    guard let bitmap = context.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
    CGImageDestinationAddImage(destination, bitmap, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
}

func writeIconSet(_ svg: String, to directory: URL) throws -> [[String: String]] {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var slots: [[String: String]] = []
    let simple = svg.replacingOccurrences(of: "<use xlink:href=\"#details\"/>", with: "")
    for points in [16, 32, 128, 256, 512] {
        let size = "\(points)x\(points)"
        for scale in [1, 2] {
            let filename = "icon_\(size)\(scale == 2 ? "@2x" : "").png"
            slots.append(["idiom": "mac", "size": size, "scale": "\(scale)x", "filename": filename])
            let data = try png(points <= 32 ? simple : svg, pixels: points * scale)
            try data.write(to: directory.appending(path: filename), options: .atomic)
        }
    }
    return slots
}

let master = try String(contentsOfFile: "App/Icons/AppIcon.svg", encoding: .utf8)
let development = master.replacingOccurrences(of: "</svg>", with: "<use xlink:href=\"#badge\"/>\n</svg>")
// Dev packaging stages only its own icon set, leaving the checked-in resources untouched.
if let destination = CommandLine.arguments.dropFirst().first {
    _ = try writeIconSet(development, to: URL(filePath: destination))
    exit(0)
}

let icons = URL(filePath: ".build/icons")
_ = try writeIconSet(development, to: icons.appending(path: "AppIcon-Dev.iconset"))
try development.write(to: icons.appending(path: "AppIcon-Dev.svg"), atomically: true, encoding: .utf8)
let catalog = URL(filePath: "App/Assets.xcassets/AppIcon.appiconset")
let slots = try writeIconSet(master, to: catalog)
let manifest: [String: Any] = ["images": slots, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
try (json + Data([10])).write(to: catalog.appending(path: "Contents.json"), options: .atomic)

let templates = URL(filePath: "Sources/CaretClipApp/Resources/StatusIcons")
for state in ["active", "paused", "ignoreNextCopy", "accessDenied"] {
    let name = "status-\(state)"
    let svg = try String(contentsOf: templates.appending(path: "\(name).svg"), encoding: .utf8)
    for (suffix, pixels) in [("", 18), ("@2x", 36)] {
        let file = templates.appending(path: "\(name)\(suffix).png")
        try png(svg, pixels: pixels).write(to: file, options: .atomic)
    }
}
