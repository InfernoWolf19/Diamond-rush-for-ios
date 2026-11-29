import Foundation

/// Minimal Java class-file reader (CLDC 1.0 era: no floats/doubles needed, but the
/// constant pool parser still understands every tag).
struct ClassFormatError: Error, CustomStringConvertible {
    let description: String
}

enum CPEntry {
    case none
    case utf8(String)
    case int(Int32)
    case float(UInt32)
    case long(Int64)
    case double(UInt64)
    case cls(nameIndex: Int)
    case string(utf8Index: Int)
    case field(classIndex: Int, natIndex: Int)
    case method(classIndex: Int, natIndex: Int)
    case imethod(classIndex: Int, natIndex: Int)
    case nameAndType(nameIndex: Int, descIndex: Int)
}

struct ExceptionEntry {
    let start: Int
    let end: Int
    let handler: Int
    let catchType: Int // constant-pool class index, 0 = any
}

struct MethodInfo {
    let access: Int
    let name: String
    let desc: String
    var maxStack = 0
    var maxLocals = 0
    var code: [UInt8] = []
    var exceptions: [ExceptionEntry] = []
}

struct FieldInfo {
    let access: Int
    let name: String
    let desc: String
}

final class ClassFile {
    var pool: [CPEntry] = [.none]
    var access = 0
    var name = ""
    var superName: String?
    var interfaces: [String] = []
    var fields: [FieldInfo] = []
    var methods: [MethodInfo] = []

    static let ACC_STATIC = 0x0008
    static let ACC_NATIVE = 0x0100
    static let ACC_INTERFACE = 0x0200
    static let ACC_ABSTRACT = 0x0400
    static let ACC_SYNCHRONIZED = 0x0020

    init(data: [UInt8]) throws {
        var p = 0
        func u1() throws -> Int {
            guard p < data.count else { throw ClassFormatError(description: "truncated") }
            defer { p += 1 }
            return Int(data[p])
        }
        func u2() throws -> Int { let a = try u1(); let b = try u1(); return (a << 8) | b }
        func u4() throws -> UInt32 {
            let a = try u2(); let b = try u2()
            return (UInt32(a) << 16) | UInt32(b)
        }

        func skipAttributes() throws {
            let n = try u2()
            for _ in 0..<n {
                _ = try u2()
                let len = Int(try u4())
                p += len
            }
        }

        guard try u4() == 0xCAFEBABE else { throw ClassFormatError(description: "bad magic") }
        _ = try u2(); _ = try u2()
        let cpCount = try u2()
        var i = 1
        while i < cpCount {
            let tag = try u1()
            switch tag {
            case 1:
                let len = try u2()
                guard p + len <= data.count else { throw ClassFormatError(description: "utf8") }
                pool.append(.utf8(ClassFile.decodeModifiedUTF8(Array(data[p..<(p + len)]))))
                p += len
            case 3: pool.append(.int(Int32(bitPattern: try u4())))
            case 4: pool.append(.float(try u4()))
            case 5:
                let hi = UInt64(try u4()); let lo = UInt64(try u4())
                pool.append(.long(Int64(bitPattern: (hi << 32) | lo)))
                pool.append(.none)
                i += 1
            case 6:
                let hi = UInt64(try u4()); let lo = UInt64(try u4())
                pool.append(.double((hi << 32) | lo))
                pool.append(.none)
                i += 1
            case 7: pool.append(.cls(nameIndex: try u2()))
            case 8: pool.append(.string(utf8Index: try u2()))
            case 9: pool.append(.field(classIndex: try u2(), natIndex: try u2()))
            case 10: pool.append(.method(classIndex: try u2(), natIndex: try u2()))
            case 11: pool.append(.imethod(classIndex: try u2(), natIndex: try u2()))
            case 12: pool.append(.nameAndType(nameIndex: try u2(), descIndex: try u2()))
            default: throw ClassFormatError(description: "bad constant tag \(tag)")
            }
            i += 1
        }

        access = try u2()
        name = try className(try u2()) ?? ""
        superName = try className(try u2())
        let ifaceCount = try u2()
        for _ in 0..<ifaceCount {
            if let n = try className(try u2()) { interfaces.append(n) }
        }

        let fieldCount = try u2()
        for _ in 0..<fieldCount {
            let acc = try u2()
            let n = try utf8(try u2())
            let d = try utf8(try u2())
            try skipAttributes()
            fields.append(FieldInfo(access: acc, name: n, desc: d))
        }

        let methodCount = try u2()
        for _ in 0..<methodCount {
            let acc = try u2()
            let n = try utf8(try u2())
            let d = try utf8(try u2())
            var m = MethodInfo(access: acc, name: n, desc: d)
            let attrCount = try u2()
            for _ in 0..<attrCount {
                let attrName = try utf8(try u2())
                let len = Int(try u4())
                let end = p + len
                if attrName == "Code" {
                    m.maxStack = try u2()
                    m.maxLocals = try u2()
                    let codeLen = Int(try u4())
                    m.code = Array(data[p..<(p + codeLen)])
                    p += codeLen
                    let excCount = try u2()
                    for _ in 0..<excCount {
                        m.exceptions.append(ExceptionEntry(start: try u2(), end: try u2(),
                                                           handler: try u2(), catchType: try u2()))
                    }
                }
                p = end
            }
            methods.append(m)
        }
    }

    func utf8(_ index: Int) throws -> String {
        guard index > 0, index < pool.count, case .utf8(let s) = pool[index] else {
            throw ClassFormatError(description: "bad utf8 index \(index)")
        }
        return s
    }

    func className(_ index: Int) throws -> String? {
        if index == 0 { return nil }
        guard index < pool.count, case .cls(let ni) = pool[index] else {
            throw ClassFormatError(description: "bad class index \(index)")
        }
        return try utf8(ni)
    }

    func memberRef(_ index: Int) throws -> (cls: String, name: String, desc: String) {
        let classIndex: Int
        let natIndex: Int
        switch pool[index] {
        case .field(let c, let n), .method(let c, let n), .imethod(let c, let n):
            classIndex = c; natIndex = n
        default:
            throw ClassFormatError(description: "bad member ref \(index)")
        }
        guard let c = try className(classIndex), case .nameAndType(let ni, let di) = pool[natIndex] else {
            throw ClassFormatError(description: "bad member ref \(index)")
        }
        return (c, try utf8(ni), try utf8(di))
    }

    static func decodeModifiedUTF8(_ bytes: [UInt8]) -> String {
        var units: [UInt16] = []
        var i = 0
        while i < bytes.count {
            let b = Int(bytes[i])
            if b < 0x80 {
                units.append(UInt16(b)); i += 1
            } else if b & 0xE0 == 0xC0, i + 1 < bytes.count {
                units.append(UInt16(((b & 0x1F) << 6) | (Int(bytes[i + 1]) & 0x3F))); i += 2
            } else if b & 0xF0 == 0xE0, i + 2 < bytes.count {
                units.append(UInt16(((b & 0x0F) << 12) | ((Int(bytes[i + 1]) & 0x3F) << 6)
                                    | (Int(bytes[i + 2]) & 0x3F)))
                i += 3
            } else {
                units.append(UInt16(b)); i += 1
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// Number of argument slots (long/double count as two) and the return kind of a descriptor.
func parseDescriptor(_ desc: String) -> (argSlots: Int, ret: Character) {
    var slots = 0
    var chars = Array(desc.utf8).map { Character(UnicodeScalar($0)) }
    var i = 1
    while i < chars.count, chars[i] != ")" {
        switch chars[i] {
        case "J", "D": slots += 2; i += 1
        case "L":
            while chars[i] != ";" { i += 1 }
            slots += 1; i += 1
        case "[":
            while chars[i] == "[" { i += 1 }
            if chars[i] == "L" { while chars[i] != ";" { i += 1 } }
            slots += 1; i += 1
        default: slots += 1; i += 1
        }
    }
    chars.removeFirst(min(i + 1, chars.count))
    return (slots, chars.first ?? "V")
}
