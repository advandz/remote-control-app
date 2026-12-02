//
//  Framebuffer.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import CoreGraphics

/// Local copy of the remote screen that the RFB decoders draw into.
/// 32-bit BGRX little-endian pixels (0xXXRRGGBB when read as UInt32), matching
/// the pixel format we request from the server so raw data can be copied directly.
final class Framebuffer {
    private(set) var width: Int
    private(set) var height: Int
    private(set) var pixels: UnsafeMutablePointer<UInt32>

    init(width: Int, height: Int) {
        self.width = max(width, 1)
        self.height = max(height, 1)
        pixels = .allocate(capacity: self.width * self.height)
        pixels.initialize(repeating: 0xFF000000, count: self.width * self.height)
    }

    deinit { pixels.deallocate() }

    /// Reallocates for a new desktop size; contents are reset to black.
    func resize(width w: Int, height h: Int) {
        pixels.deallocate()
        width = max(w, 1); height = max(h, 1)
        pixels = .allocate(capacity: width * height)
        pixels.initialize(repeating: 0xFF000000, count: width * height)
    }

    /// Intersects a rectangle with the framebuffer; nil if nothing is visible.
    @inline(__always) func clip(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> (Int, Int, Int, Int)? {
        let x0 = max(0, x), y0 = max(0, y)
        let x1 = min(width, x + w), y1 = min(height, y + h)
        guard x1 > x0, y1 > y0 else { return nil }
        return (x0, y0, x1 - x0, y1 - y0)
    }

    /// Fills a rectangle with one colour, clipped to the framebuffer.
    func fill(x: Int, y: Int, w: Int, h: Int, color: UInt32) {
        guard let (cx, cy, cw, ch) = clip(x, y, w, h) else { return }
        for row in cy..<(cy + ch) {
            (pixels + row * width + cx).update(repeating: color, count: cw)
        }
    }

    /// Sets one pixel; out-of-bounds writes are ignored so bad server data can't crash us.
    @inline(__always) func set(_ x: Int, _ y: Int, _ color: UInt32) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        pixels[y * width + x] = color
    }

    /// RFB CopyRect: copies a region of the framebuffer onto itself.
    func copyRect(srcX: Int, srcY: Int, x: Int, y: Int, w: Int, h: Int) {
        guard let (_, _, cw, ch) = clip(x, y, w, h),
              srcX >= 0, srcY >= 0, srcX + cw <= width, srcY + ch <= height,
              x >= 0, y >= 0 else { return }
        // When moving down, copy bottom-up so overlapping source rows aren't overwritten first.
        let rows: [Int] = srcY < y ? Array((0..<ch).reversed()) : Array(0..<ch)
        for r in rows {
            let src = pixels + (srcY + r) * width + srcX
            let dst = pixels + (y + r) * width + x
            memmove(dst, src, cw * 4)
        }
    }

    /// Creates an immutable snapshot image of the current contents.
    func makeImage() -> CGImage? {
        let bytes = width * height * 4
        // CFDataCreate copies the pixels, so the image stays valid while decoding continues.
        guard let data = CFDataCreate(nil, UnsafeRawPointer(pixels).assumingMemoryBound(to: UInt8.self), bytes),
              let provider = CGDataProvider(data: data) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}
