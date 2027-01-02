import Foundation
import ImageIO
import Metal

/// ImageIO's arbitrary-ratio thumbnail resampling is serial. On unified memory, share its decoded
/// pixels with Metal and write the final CGImage directly, without copying either bitmap.
struct PreviewScaler {
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, device.supportsFamily(.apple4),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shader, options: nil),
              let resize = library.makeFunction(name: "resize"),
              let pipeline = try? device.makeComputePipelineState(function: resize)
        else { return nil }
        self.queue = queue
        self.pipeline = pipeline
    }

    func scale(_ source: CGImageSource, original: CGSize, limit: Int) throws -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              CGSize(width: image.width, height: image.height) == original, image.decode == nil,
              image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.bytesPerRow == image.width * 4,
              let space = image.colorSpace, space.model == .rgb, !CGColorSpaceUsesITUR_2100TF(space),
              [.byteOrderDefault, .byteOrder32Big].contains(image.bitmapInfo.intersection(.byteOrderMask)),
              [.noneSkipLast, .premultipliedLast, .last].contains(image.alphaInfo)
        else { return nil }
        try Task.checkCancellation()
        let longest = max(image.width, image.height)
        let width = image.width * limit / longest
        let height = image.height * limit / longest
        let count = width * height * 4
        guard let address = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), address != MAP_FAILED else { return nil }
        let output = NSData(bytesNoCopy: address, length: count) { munmap($0, $1) }
        guard let destination = buffer(address, count: count), let prepare = queue.makeCommandBuffer(),
              let fill = prepare.makeBlitCommandEncoder() else { return nil }
        // Fault in the destination on the GPU while ImageIO decodes the source on the CPU.
        fill.fill(buffer: destination, range: 0 ..< count, value: 0)
        fill.endEncoding()
        prepare.commit()
        let decoded = image.dataProvider?.data
        withExtendedLifetime(output) { prepare.waitUntilCompleted() }
        try Task.checkCancellation()
        guard prepare.status == .completed, let pixels = decoded, CFDataGetLength(pixels) == image.bytesPerRow * image.height,
              let base = CFDataGetBytePtr(pixels), let input = buffer(UnsafeMutableRawPointer(mutating: base), count: CFDataGetLength(pixels)),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder()
        else { return nil }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(input, offset: 0, index: 0)
        encoder.setBuffer(destination, offset: 0, index: 1)
        var sizes = SIMD4(UInt32(image.width), UInt32(image.height), UInt32(width), UInt32(height))
        var straight: UInt32 = image.alphaInfo == .last ? 1 : 0
        encoder.setBytes(&sizes, length: MemoryLayout.size(ofValue: sizes), index: 2)
        encoder.setBytes(&straight, length: MemoryLayout.size(ofValue: straight), index: 3)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
        encoder.endEncoding()
        command.commit()
        withExtendedLifetime((pixels, output)) { command.waitUntilCompleted() }
        try Task.checkCancellation()
        guard command.status == .completed, let provider = CGDataProvider(data: output as CFData) else { return nil }
        let alpha: CGImageAlphaInfo = image.alphaInfo == .noneSkipLast ? .noneSkipLast : .premultipliedLast
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: image.renderingIntent)
    }

    private func buffer(_ address: UnsafeMutableRawPointer, count: Int) -> MTLBuffer? {
        let page = Int(getpagesize())
        guard Int(bitPattern: address).isMultiple(of: page) else { return nil }
        let length = (count + page - 1) / page * page
        return queue.device.makeBuffer(bytesNoCopy: address, length: length, options: .storageModeShared, deallocator: nil)
    }

    /// Premultiply straight-alpha PNG pixels before interpolation to avoid dark transparent edges.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    half4 pixel(device const uchar4 *source, uint width, uint2 p, bool straight) {
        half4 color = half4(source[p.y * width + p.x]);
        if (straight) color.rgb *= color.a / 255.0h;
        return color;
    }

    kernel void resize(device const uchar4 *source [[buffer(0)]], device uchar4 *target [[buffer(1)]],
                       constant uint4 &size [[buffer(2)]], constant uint &straight [[buffer(3)]],
                       uint2 p [[thread_position_in_grid]]) {
        float2 pos = (float2(p) + 0.5) * float2(size.xy) / float2(size.zw) - 0.5;
        uint2 a = uint2(pos);
        uint2 b = min(a + 1, size.xy - 1);
        half2 t = half2(fract(pos));
        half4 top = mix(pixel(source, size.x, a, straight), pixel(source, size.x, uint2(b.x, a.y), straight), t.x);
        half4 bottom = mix(pixel(source, size.x, uint2(a.x, b.y), straight), pixel(source, size.x, b, straight), t.x);
        target[p.y * size.z + p.x] = uchar4(round(mix(top, bottom, t.y)));
    }
    """
}
