import Foundation

/// A JVM slot. `long` values occupy two slots on stacks/locals (the value followed by
/// `.top`), exactly like the real JVM, so dup2/pop2 and local indexing behave.
enum V {
    case none
    case top
    case int(Int32)
    case long(Int64)
    case ref(Obj?)

    static let null = V.ref(nil)
}

class Obj {
    let cls: JClass
    init(_ cls: JClass) { self.cls = cls }
}

/// Ordinary object: instance fields plus an optional native payload for built-in classes.
final class Inst: Obj {
    var fields: [V]
    var native: AnyObject?
    init(_ cls: JClass, fieldCount: Int, defaults: [V]) {
        fields = defaults.isEmpty ? [V](repeating: .int(0), count: fieldCount) : defaults
        super.init(cls)
    }
}

final class JStr: Obj {
    var chars: [UInt16]
    init(_ cls: JClass, chars: [UInt16]) {
        self.chars = chars
        super.init(cls)
    }
    var string: String { String(decoding: chars, as: UTF16.self) }
}

enum ArrKind: Character {
    case bool = "Z", char = "C", float = "F", double = "D", byte = "B", short = "S", int = "I",
         long = "J", ref = "L"
}

final class JArr: Obj {
    let kind: ArrKind
    let count: Int
    var b: [Int8] = []     // boolean + byte
    var s: [Int16] = []
    var c: [UInt16] = []
    var i: [Int32] = []    // int (+ float bits)
    var l: [Int64] = []    // long (+ double bits)
    var r: [Obj?] = []

    init(_ cls: JClass, kind: ArrKind, count: Int) {
        self.kind = kind
        self.count = count
        super.init(cls)
        switch kind {
        case .bool, .byte: b = [Int8](repeating: 0, count: count)
        case .short: s = [Int16](repeating: 0, count: count)
        case .char: c = [UInt16](repeating: 0, count: count)
        case .int, .float: i = [Int32](repeating: 0, count: count)
        case .long, .double: l = [Int64](repeating: 0, count: count)
        case .ref: r = [Obj?](repeating: nil, count: count)
        }
    }
}

typealias NativeFn = (VM, [V]) throws -> V

final class Method {
    unowned let cls: JClass
    let name: String
    let desc: String
    let access: Int
    let key: Int
    let argSlots: Int
    let returnKind: Character
    var maxStack = 0
    var maxLocals = 0
    var code: [UInt8] = []
    var exceptions: [ExceptionEntry] = []
    var native: NativeFn?

    var isStatic: Bool { access & ClassFile.ACC_STATIC != 0 }
    var isSynchronized: Bool { access & ClassFile.ACC_SYNCHRONIZED != 0 }

    init(cls: JClass, name: String, desc: String, access: Int, key: Int) {
        self.cls = cls
        self.name = name
        self.desc = desc
        self.access = access
        self.key = key
        let d = parseDescriptor(desc)
        argSlots = d.argSlots + (access & ClassFile.ACC_STATIC != 0 ? 0 : 1)
        returnKind = d.ret
    }
}

final class JClass {
    let name: String
    var superclass: JClass?
    var interfaces: [JClass] = []
    var isInterface = false
    var file: ClassFile?
    var methods: [Int: Method] = [:]
    var instanceSlots: [String: Int] = [:]
    var instanceDefaults: [V] = []
    var staticSlots: [String: Int] = [:]
    var statics: [V] = []
    var initialized = false
    var initializing = false
    /// Resolved constant-pool caches (per class).
    var methodCache: [Int: Method] = [:]
    var fieldCache: [Int: (cls: JClass, slot: Int)] = [:]
    var classCache: [Int: JClass] = [:]
    var stringCache: [Int: JStr] = [:]
    /// Virtual dispatch cache: method key -> implementation.
    var vtable: [Int: Method?] = [:]
    var isThrowable = false
    /// Creates the right native-backed object for built-in classes on `new`.
    var factory: ((JClass) -> Obj)?

    init(name: String) { self.name = name }

    func isSubclass(of other: JClass) -> Bool {
        if self === other { return true }
        if let s = superclass, s.isSubclass(of: other) { return true }
        for i in interfaces where i.isSubclass(of: other) { return true }
        return false
    }

    func lookup(_ key: Int) -> Method? {
        if let cached = vtable[key] { return cached }
        var found: Method?
        var c: JClass? = self
        while let cur = c {
            if let m = cur.methods[key] { found = m; break }
            c = cur.superclass
        }
        if found == nil { found = lookupInterfaces(key) }
        vtable[key] = found
        return found
    }

    private func lookupInterfaces(_ key: Int) -> Method? {
        var c: JClass? = self
        while let cur = c {
            for i in cur.interfaces {
                if let m = i.methods[key] { return m }
                if let m = i.lookupInterfaces(key) { return m }
            }
            c = cur.superclass
        }
        return nil
    }
}

struct JavaThrow: Error {
    let obj: Inst
}

struct VMError: Error, CustomStringConvertible {
    let description: String
}

// MARK: - Native argument helpers

extension Array where Element == V {
    func int(_ i: Int) -> Int32 {
        if case .int(let v) = self[i] { return v }
        return 0
    }
    func long(_ i: Int) -> Int64 {
        if case .long(let v) = self[i] { return v }
        return 0
    }
    func ref(_ i: Int) -> Obj? {
        if case .ref(let o) = self[i] { return o }
        return nil
    }
    func inst(_ i: Int) -> Inst? { ref(i) as? Inst }
    func str(_ i: Int) -> JStr? { ref(i) as? JStr }
    func arr(_ i: Int) -> JArr? { ref(i) as? JArr }
}
