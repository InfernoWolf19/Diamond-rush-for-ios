import Foundation

/// Pure-Swift DEFLATE (RFC 1951) decoder, enough for PNG.
struct Inflater {
    private var data: [UInt8]
    private var pos = 0
    private var bitBuf: UInt32 = 0
    private var bitCnt = 0
    private(set) var out: [UInt8] = []

    private static let lenBase: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lenExtra: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distBase: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distExtra: [Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int] = []
        init(lengths: [Int]) {
            symbols = [Int](repeating: 0, count: lengths.count)
            for l in lengths { counts[l] += 1 }
            counts[0] = 0
            var offs = [Int](repeating: 0, count: 16)
            for i in 1..<16 { offs[i] = offs[i - 1] + counts[i - 1] }
            for (s, l) in lengths.enumerated() where l != 0 {
                symbols[offs[l]] = s
                offs[l] += 1
            }
        }
    }

    init(zlib bytes: [UInt8]) {
        data = Array(bytes.dropFirst(2)) // skip zlib header
    }

    private mutating func bits(_ n: Int) -> Int? {
        while bitCnt < n {
            guard pos < data.count else { return nil }
            bitBuf |= UInt32(data[pos]) << UInt32(bitCnt)
            pos += 1
            bitCnt += 8
        }
        let v = Int(bitBuf & ((1 << UInt32(n)) - 1))
        bitBuf >>= UInt32(n)
        bitCnt -= n
        return v
    }

    private mutating func decode(_ h: Huffman) -> Int? {
        var code = 0, first = 0, index = 0
        for len in 1..<16 {
            guard let b = bits(1) else { return nil }
            code |= b
            let count = h.counts[len]
            if code - count < first { return h.symbols[index + (code - first)] }
            index += count
            first += count
            first <<= 1
            code <<= 1
        }
        return nil
    }

    mutating func run() -> [UInt8]? {
        var final = 0
        repeat {
            guard let f = bits(1), let type = bits(2) else { return nil }
            final = f
            switch type {
            case 0:
                bitBuf = 0; bitCnt = 0
                guard pos + 4 <= data.count else { return nil }
                let len = Int(data[pos]) | (Int(data[pos + 1]) << 8)
                pos += 4
                guard pos + len <= data.count else { return nil }
                out.append(contentsOf: data[pos..<(pos + len)])
                pos += len
            case 1:
                var l = [Int](repeating: 8, count: 288)
                for i in 144..<256 { l[i] = 9 }
                for i in 256..<280 { l[i] = 7 }
                guard block(Huffman(lengths: l), Huffman(lengths: [Int](repeating: 5, count: 30))) else { return nil }
            case 2:
                guard let nlen = bits(5), let ndist = bits(5), let ncode = bits(4) else { return nil }
                let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                var cl = [Int](repeating: 0, count: 19)
                for i in 0..<(ncode + 4) { guard let v = bits(3) else { return nil }; cl[order[i]] = v }
                let clh = Huffman(lengths: cl)
                var lengths: [Int] = []
                while lengths.count < nlen + 257 + ndist + 1 {
                    guard let sym = decode(clh) else { return nil }
                    if sym < 16 { lengths.append(sym) } else {
                        var prev = 0, rep = 0
                        if sym == 16 { guard let p = lengths.last, let r = bits(2) else { return nil }; prev = p; rep = 3 + r }
                        else if sym == 17 { guard let r = bits(3) else { return nil }; rep = 3 + r }
                        else { guard let r = bits(7) else { return nil }; rep = 11 + r }
                        lengths.append(contentsOf: [Int](repeating: prev, count: rep))
                    }
                }
                let lit = Huffman(lengths: Array(lengths[0..<(nlen + 257)]))
                let dist = Huffman(lengths: Array(lengths[(nlen + 257)..<(nlen + 257 + ndist + 1)]))
                guard block(lit, dist) else { return nil }
            default: return nil
            }
        } while final == 0
        return out
    }

    private mutating func block(_ lit: Huffman, _ dist: Huffman) -> Bool {
        while true {
            guard let sym = decode(lit) else { return false }
            if sym < 256 { out.append(UInt8(sym)) }
            else if sym == 256 { return true }
            else {
                let s = sym - 257
                guard s < 29, let eb = bits(Inflater.lenExtra[s]) else { return false }
                let len = Inflater.lenBase[s] + eb
                guard let ds = decode(dist), ds < 30, let db = bits(Inflater.distExtra[ds]) else { return false }
                let d = Inflater.distBase[ds] + db
                guard d <= out.count else { return false }
                for _ in 0..<len { out.append(out[out.count - d]) }
            }
        }
    }
}

/// Decodes 8-bit PNGs (greyscale, truecolour, palette, with/without alpha), non-interlaced.
func decodePNG(_ d: [UInt8]) -> Bitmap? {
    guard d.count > 33, Array(d[0..<8]) == [137, 80, 78, 71, 13, 10, 26, 10] else { return nil }
    var pos = 8
    var width = 0, height = 0, depth = 0, colorType = 0, interlace = 0
    var palette: [UInt32] = []
    var trns: [UInt8] = []
    var idat: [UInt8] = []
    func be32(_ p: Int) -> Int { (Int(d[p]) << 24) | (Int(d[p + 1]) << 16) | (Int(d[p + 2]) << 8) | Int(d[p + 3]) }
    while pos + 8 <= d.count {
        let len = be32(pos)
        let type = String(decoding: d[(pos + 4)..<(pos + 8)], as: UTF8.self)
        let body = pos + 8
        guard body + len <= d.count else { return nil }
        switch type {
        case "IHDR":
            width = be32(body); height = be32(body + 4)
            depth = Int(d[body + 8]); colorType = Int(d[body + 9]); interlace = Int(d[body + 12])
        case "PLTE":
            palette = (0..<(len / 3)).map { 0xFF000000 | (UInt32(d[body + $0 * 3]) << 16) | (UInt32(d[body + $0 * 3 + 1]) << 8) | UInt32(d[body + $0 * 3 + 2]) }
        case "tRNS": trns = Array(d[body..<(body + len)])
        case "IDAT": idat.append(contentsOf: d[body..<(body + len)])
        default: break
        }
        pos = body + len + 4
        if type == "IEND" { break }
    }
    guard width > 0, height > 0, interlace == 0, depth <= 8 else { return nil }
    let channels: Int
    switch colorType {
    case 0: channels = 1
    case 2: channels = 3
    case 3: channels = 1
    case 4: channels = 2
    case 6: channels = 4
    default: return nil
    }
    var inf = Inflater(zlib: idat)
    guard let raw = inf.run() else { return nil }
    let bitsPerPixel = channels * depth
    let bpp = max(1, bitsPerPixel / 8)
    let stride = (width * bitsPerPixel + 7) / 8
    guard raw.count >= (stride + 1) * height else { return nil }
    var rows = [UInt8](repeating: 0, count: stride * height)
    for y in 0..<height {
        let filter = raw[y * (stride + 1)]
        for x in 0..<stride {
            let cur = raw[y * (stride + 1) + 1 + x]
            let a = x >= bpp ? Int(rows[y * stride + x - bpp]) : 0
            let b = y > 0 ? Int(rows[(y - 1) * stride + x]) : 0
            let c = (x >= bpp && y > 0) ? Int(rows[(y - 1) * stride + x - bpp]) : 0
            var v = Int(cur)
            switch filter {
            case 1: v += a
            case 2: v += b
            case 3: v += (a + b) / 2
            case 4:
                let p = a + b - c
                let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                v += (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c)
            default: break
            }
            rows[y * stride + x] = UInt8(truncatingIfNeeded: v)
        }
    }
    let bmp = Bitmap(width: width, height: height)
    for y in 0..<height {
        for x in 0..<width {
            func sample(_ ch: Int) -> Int {
                if depth == 8 { return Int(rows[y * stride + x * channels + ch]) }
                let bitIndex = (x * channels + ch) * depth
                let byte = Int(rows[y * stride + bitIndex / 8])
                let shift = 8 - depth - (bitIndex % 8)
                return (byte >> shift) & ((1 << depth) - 1)
            }
            var argb: UInt32
            switch colorType {
            case 0:
                var g = sample(0)
                if depth < 8 { g = g * 255 / ((1 << depth) - 1) }
                argb = 0xFF000000 | UInt32(g << 16 | g << 8 | g)
            case 2:
                argb = 0xFF000000 | UInt32(sample(0) << 16 | sample(1) << 8 | sample(2))
            case 3:
                let i = sample(0)
                argb = i < palette.count ? palette[i] : 0xFF000000
                if i < trns.count { argb = (argb & 0x00FFFFFF) | (UInt32(trns[i]) << 24) }
            case 4:
                let g = sample(0)
                argb = (UInt32(sample(1)) << 24) | UInt32(g << 16 | g << 8 | g)
            default:
                argb = (UInt32(sample(3)) << 24) | UInt32(sample(0) << 16 | sample(1) << 8 | sample(2))
            }
            bmp.pixels[y * width + x] = argb
        }
    }
    return bmp
}
