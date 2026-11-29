import Foundation

/// ARGB (0xAARRGGBB) pixel buffer; the equivalent of a MIDP `Image`.
final class Bitmap {
    let width: Int
    let height: Int
    var pixels: [UInt32]
    var mutable = false

    init(width: Int, height: Int) {
        self.width = max(width, 0)
        self.height = max(height, 0)
        pixels = [UInt32](repeating: 0, count: self.width * self.height)
    }

    func fill(_ argb: UInt32) {
        for i in 0..<pixels.count { pixels[i] = argb }
    }
}

/// MIDP `Graphics` bound to a bitmap. Clip is stored in device (untranslated) coordinates.
final class GContext {
    let target: Bitmap
    var tx = 0
    var ty = 0
    var clipX = 0
    var clipY = 0
    var clipW: Int
    var clipH: Int
    var color: UInt32 = 0xFF000000

    init(target: Bitmap) {
        self.target = target
        clipW = target.width
        clipH = target.height
    }

    // MARK: State

    func setColor(r: Int, g: Int, b: Int) {
        color = 0xFF000000 | UInt32((r & 255) << 16) | UInt32((g & 255) << 8) | UInt32(b & 255)
    }

    func setColor(rgb: Int32) {
        color = 0xFF000000 | (UInt32(bitPattern: rgb) & 0x00FFFFFF)
    }

    func setClip(x: Int, y: Int, w: Int, h: Int) {
        clipX = x + tx
        clipY = y + ty
        clipW = max(w, 0)
        clipH = max(h, 0)
        intersectWithBounds()
    }

    func clipRect(x: Int, y: Int, w: Int, h: Int) {
        let x0 = max(clipX, x + tx), y0 = max(clipY, y + ty)
        let x1 = min(clipX + clipW, x + tx + w), y1 = min(clipY + clipH, y + ty + h)
        clipX = x0
        clipY = y0
        clipW = max(0, x1 - x0)
        clipH = max(0, y1 - y0)
    }

    private func intersectWithBounds() {
        let x0 = max(0, clipX), y0 = max(0, clipY)
        let x1 = min(target.width, clipX + clipW), y1 = min(target.height, clipY + clipH)
        clipX = x0
        clipY = y0
        clipW = max(0, x1 - x0)
        clipH = max(0, y1 - y0)
    }

    // MARK: Primitives

    func fillRect(x: Int, y: Int, w: Int, h: Int) {
        guard w > 0, h > 0 else { return }
        let x0 = max(clipX, x + tx), y0 = max(clipY, y + ty)
        let x1 = min(clipX + clipW, x + tx + w), y1 = min(clipY + clipH, y + ty + h)
        guard x0 < x1, y0 < y1 else { return }
        let c = color
        let stride = target.width
        target.pixels.withUnsafeMutableBufferPointer { p in
            for yy in y0..<y1 {
                let row = yy * stride
                for xx in x0..<x1 { p[row + xx] = c }
            }
        }
    }

    func drawRect(x: Int, y: Int, w: Int, h: Int) {
        guard w >= 0, h >= 0 else { return }
        drawLine(x, y, x + w, y)
        drawLine(x, y + h, x + w, y + h)
        drawLine(x, y, x, y + h)
        drawLine(x + w, y, x + w, y + h)
    }

    private func plot(_ x: Int, _ y: Int) {
        guard x >= clipX, y >= clipY, x < clipX + clipW, y < clipY + clipH else { return }
        target.pixels[y * target.width + x] = color
    }

    func drawLine(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int) {
        var x = x1 + tx, y = y1 + ty
        let ex = x2 + tx, ey = y2 + ty
        let dx = abs(ex - x), dy = -abs(ey - y)
        let sx = x < ex ? 1 : -1, sy = y < ey ? 1 : -1
        var err = dx + dy
        while true {
            plot(x, y)
            if x == ex && y == ey { break }
            let e2 = 2 * err
            if e2 >= dy { err += dy; x += sx }
            if e2 <= dx { err += dx; y += sy }
        }
    }

    // MARK: Images

    @inline(__always)
    private func blend(_ src: UInt32, into dst: inout UInt32) {
        let a = Int(src >> 24)
        if a == 255 { dst = src; return }
        if a == 0 { return }
        let inv = 255 - a
        let sr = Int((src >> 16) & 255), sg = Int((src >> 8) & 255), sb = Int(src & 255)
        let dr = Int((dst >> 16) & 255), dg = Int((dst >> 8) & 255), db = Int(dst & 255)
        let r = (sr * a + dr * inv) / 255, g = (sg * a + dg * inv) / 255, b = (sb * a + db * inv) / 255
        dst = 0xFF000000 | UInt32(r << 16) | UInt32(g << 8) | UInt32(b)
    }

    /// MIDP `drawRegion` including all eight transforms and anchor handling.
    func drawRegion(_ src: Bitmap, sx: Int, sy: Int, w: Int, h: Int, transform: Int,
                    dx: Int, dy: Int, anchor: Int) {
        guard w > 0, h > 0, sx >= 0, sy >= 0, sx + w <= src.width, sy + h <= src.height else { return }
        let swap = transform >= 4
        let tw = swap ? h : w
        let th = swap ? w : h
        var px = dx, py = dy
        if anchor & 1 != 0 { px -= tw / 2 } else if anchor & 8 != 0 { px -= tw }
        if anchor & 2 != 0 { py -= th / 2 } else if anchor & 32 != 0 { py -= th }
        px += tx
        py += ty
        let x0 = max(clipX, px), y0 = max(clipY, py)
        let x1 = min(clipX + clipW, px + tw), y1 = min(clipY + clipH, py + th)
        guard x0 < x1, y0 < y1 else { return }
        let dstStride = target.width
        let srcStride = src.width
        src.pixels.withUnsafeBufferPointer { sp in
            target.pixels.withUnsafeMutableBufferPointer { dp in
                for yy in y0..<y1 {
                    let ry = yy - py
                    for xx in x0..<x1 {
                        let rx = xx - px
                        let u: Int, v: Int
                        switch transform {
                        case 0: u = rx; v = ry
                        case 1: u = rx; v = h - 1 - ry
                        case 2: u = w - 1 - rx; v = ry
                        case 3: u = w - 1 - rx; v = h - 1 - ry
                        case 4: u = ry; v = rx
                        case 5: u = ry; v = h - 1 - rx
                        case 6: u = w - 1 - ry; v = rx
                        default: u = w - 1 - ry; v = h - 1 - rx
                        }
                        let s = sp[(sy + v) * srcStride + sx + u]
                        blend(s, into: &dp[yy * dstStride + xx])
                    }
                }
            }
        }
    }

    func drawImage(_ img: Bitmap, x: Int, y: Int, anchor: Int) {
        drawRegion(img, sx: 0, sy: 0, w: img.width, h: img.height, transform: 0, dx: x, dy: y, anchor: anchor)
    }

    func drawRGB(_ rgb: [Int32], offset: Int, scanlength: Int, x: Int, y: Int, w: Int, h: Int, alpha: Bool) {
        guard w > 0, h > 0 else { return }
        for row in 0..<h {
            let yy = y + ty + row
            guard yy >= clipY, yy < clipY + clipH else { continue }
            for col in 0..<w {
                let xx = x + tx + col
                guard xx >= clipX, xx < clipX + clipW else { continue }
                let idx = offset + row * scanlength + col
                guard idx >= 0, idx < rgb.count else { continue }
                var s = UInt32(bitPattern: rgb[idx])
                if !alpha { s |= 0xFF000000 }
                blend(s, into: &target.pixels[yy * target.width + xx])
            }
        }
    }
}
