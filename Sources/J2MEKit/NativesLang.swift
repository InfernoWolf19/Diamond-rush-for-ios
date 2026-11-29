import Foundation

final class IntBox { var v: Int32; init(_ v: Int32) { self.v = v } }
final class StreamBox {
    var data: [UInt8]
    var pos = 0
    init(_ d: [UInt8]) { data = d }
}
final class SBuf { var chars: [UInt16] = [] }
final class ThreadBox {
    var runnable: Obj?
    var started = false
}

/// Hashable wrapper giving Java-like equality for String/Integer keys.
struct HKey: Hashable {
    let obj: Obj
    static func == (a: HKey, b: HKey) -> Bool {
        if let x = a.obj as? JStr, let y = b.obj as? JStr { return x.chars == y.chars }
        if let x = (a.obj as? Inst)?.native as? IntBox, let y = (b.obj as? Inst)?.native as? IntBox { return x.v == y.v }
        return a.obj === b.obj
    }
    func hash(into h: inout Hasher) {
        if let x = obj as? JStr { h.combine(x.chars) }
        else if let x = (obj as? Inst)?.native as? IntBox { h.combine(x.v) }
        else { h.combine(ObjectIdentifier(obj)) }
    }
}
final class HashBox { var map: [HKey: Obj?] = [:] }

/// java.util.Random (48-bit LCG), bit-exact.
final class JRandom {
    var seed: Int64
    init(seed s: Int64) { seed = (s ^ 0x5DEECE66D) & ((1 << 48) - 1) }
    func next(_ bits: Int) -> Int32 {
        seed = (seed &* 0x5DEECE66D &+ 0xB) & ((1 << 48) - 1)
        return Int32(truncatingIfNeeded: seed >> Int64(48 - bits))
    }
    func nextInt(_ bound: Int32) -> Int32 {
        if bound & (0 &- bound) == bound { return Int32((Int64(bound) &* Int64(next(31))) >> 31) }
        var bits: Int32, val: Int32
        repeat { bits = next(31); val = bits % bound } while bits &- val &+ (bound &- 1) < 0
        return val
    }
}

extension VM {
    @discardableResult
    func defClass(_ name: String, sup: String? = "java/lang/Object", ifaces: [String] = [],
                  isInterface: Bool = false) -> JClass {
        let c = JClass(name: name)
        if let s = sup { c.superclass = classes[s] }
        c.interfaces = ifaces.compactMap { classes[$0] }
        c.isInterface = isInterface
        c.isThrowable = c.superclass?.isThrowable ?? false
        c.initialized = true
        classes[name] = c
        return c
    }

    func def(_ c: JClass, _ name: String, _ desc: String, isStatic: Bool = false, _ fn: @escaping NativeFn) {
        let m = Method(cls: c, name: name, desc: desc, access: isStatic ? ClassFile.ACC_STATIC : 0,
                       key: key(name, desc))
        m.native = fn
        c.methods[m.key] = m
    }

    /// Abstract method declaration so interface calls can be resolved.
    func declare(_ c: JClass, _ name: String, _ desc: String) {
        let m = Method(cls: c, name: name, desc: desc, access: ClassFile.ACC_ABSTRACT, key: key(name, desc))
        c.methods[m.key] = m
    }

    func stringValue(_ o: Obj?) -> String {
        guard let o = o else { return "null" }
        if let s = o as? JStr { return s.string }
        if let i = o as? Inst {
            if let b = i.native as? IntBox { return String(b.v) }
            if let sb = i.native as? SBuf { return String(decoding: sb.chars, as: UTF16.self) }
        }
        return o.cls.name.replacingOccurrences(of: "/", with: ".") + "@" + String(UInt(bitPattern: ObjectIdentifier(o).hashValue), radix: 16)
    }

    func defineBuiltins() {
        // Object must exist first.
        let object = defClass("java/lang/Object", sup: nil)
        objectClass = object
        object.factory = nil
        def(object, "<init>", "()V") { _, _ in .none }
        def(object, "getClass", "()Ljava/lang/Class;") { vm, a in
            .ref(vm.classObject(a.ref(0)!.cls))
        }
        def(object, "hashCode", "()I") { _, a in
            .int(Int32(truncatingIfNeeded: ObjectIdentifier(a.ref(0)!).hashValue))
        }
        def(object, "equals", "(Ljava/lang/Object;)Z") { _, a in .int(a.ref(0) === a.ref(1) ? 1 : 0) }
        def(object, "toString", "()Ljava/lang/String;") { vm, a in .ref(vm.makeString(vm.stringValue(a.ref(0)))) }

        classClass = defClass("java/lang/Class")
        arrayClass = defClass("[array")
        defClass("java/lang/Runnable", sup: nil, isInterface: true)
        declare(classes["java/lang/Runnable"]!, "run", "()V")

        defineString()
        defineThrowables()
        defineMisc()
        defineStreams()
        defineMIDP()
    }

    // MARK: String / StringBuffer

    private func defineString() {
        let s = defClass("java/lang/String")
        stringClass = s
        s.factory = { c in JStr(c, chars: []) }
        func str(_ a: [V], _ i: Int) -> JStr { a.str(i)! }
        func npeCheck(_ vm: VM, _ o: Obj?) throws -> JStr {
            guard let s = o as? JStr else { throw vm.newThrowable("java/lang/NullPointerException") }
            return s
        }

        // Constructors rebuild the string in place (the instance was created empty by `new`).
        def(s, "<init>", "()V") { _, _ in .none }
        def(s, "<init>", "([BIILjava/lang/String;)V") { vm, a in
            guard let me = a.ref(0) as? JStr, let arr = a.arr(1) else { throw vm.newThrowable("java/lang/NullPointerException") }
            let off = Int(a.int(2)), len = Int(a.int(3))
            guard off >= 0, len >= 0, off + len <= arr.count else { throw vm.newThrowable("java/lang/IndexOutOfBoundsException") }
            let bytes = arr.b[off..<(off + len)].map { UInt8(bitPattern: $0) }
            let enc = a.str(4)?.string.uppercased() ?? "UTF-8"
            let text: String
            if enc.contains("8859") || enc == "ISO-8859-1" || enc == "LATIN1" {
                text = String(bytes.map { Character(UnicodeScalar($0)) })
            } else if enc.contains("16") {
                var units: [UInt16] = []
                var i = 0
                while i + 1 < bytes.count { units.append((UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1])); i += 2 }
                text = String(decoding: units, as: UTF16.self)
            } else {
                text = String(decoding: bytes, as: UTF8.self)
            }
            vm.replaceChars(me, with: Array(text.utf16))
            return .none
        }
        def(s, "<init>", "([B)V") { vm, a in
            guard let me = a.ref(0) as? JStr, let arr = a.arr(1) else { throw vm.newThrowable("java/lang/NullPointerException") }
            vm.replaceChars(me, with: Array(String(decoding: arr.b.map { UInt8(bitPattern: $0) }, as: UTF8.self).utf16))
            return .none
        }
        def(s, "length", "()I") { vm, a in .int(Int32(try npeCheck(vm, a.ref(0)).chars.count)) }
        def(s, "charAt", "(I)C") { vm, a in
            let me = try npeCheck(vm, a.ref(0)); let i = Int(a.int(1))
            guard i >= 0, i < me.chars.count else { throw vm.newThrowable("java/lang/StringIndexOutOfBoundsException") }
            return .int(Int32(me.chars[i]))
        }
        def(s, "compareTo", "(Ljava/lang/String;)I") { vm, a in
            let x = try npeCheck(vm, a.ref(0)).chars, y = try npeCheck(vm, a.ref(1)).chars
            for i in 0..<min(x.count, y.count) where x[i] != y[i] { return .int(Int32(x[i]) - Int32(y[i])) }
            return .int(Int32(x.count - y.count))
        }
        def(s, "endsWith", "(Ljava/lang/String;)Z") { vm, a in
            let x = try npeCheck(vm, a.ref(0)).chars, y = try npeCheck(vm, a.ref(1)).chars
            return .int(x.count >= y.count && Array(x.suffix(y.count)) == y ? 1 : 0)
        }
        def(s, "startsWith", "(Ljava/lang/String;)Z") { vm, a in
            let x = try npeCheck(vm, a.ref(0)).chars, y = try npeCheck(vm, a.ref(1)).chars
            return .int(x.count >= y.count && Array(x.prefix(y.count)) == y ? 1 : 0)
        }
        def(s, "equals", "(Ljava/lang/Object;)Z") { _, a in
            guard let x = a.ref(0) as? JStr, let y = a.ref(1) as? JStr else { return .int(0) }
            return .int(x.chars == y.chars ? 1 : 0)
        }
        def(s, "hashCode", "()I") { vm, a in
            var h: Int32 = 0
            for c in try npeCheck(vm, a.ref(0)).chars { h = h &* 31 &+ Int32(c) }
            return .int(h)
        }
        def(s, "toString", "()Ljava/lang/String;") { _, a in .ref(a.ref(0)) }
        def(s, "getBytes", "()[B") { vm, a in
            let me = try npeCheck(vm, a.ref(0))
            let bytes = Array(me.string.utf8)
            let arr = JArr(vm.arrayClass, kind: .byte, count: bytes.count)
            for i in 0..<bytes.count { arr.b[i] = Int8(bitPattern: bytes[i]) }
            return .ref(arr)
        }
        def(s, "indexOf", "(I)I") { vm, a in
            let me = try npeCheck(vm, a.ref(0)).chars; let ch = UInt16(truncatingIfNeeded: a.int(1))
            return .int(Int32(me.firstIndex(of: ch) ?? -1))
        }
        def(s, "indexOf", "(II)I") { vm, a in
            let me = try npeCheck(vm, a.ref(0)).chars; let ch = UInt16(truncatingIfNeeded: a.int(1))
            let from = max(0, Int(a.int(2)))
            guard from < me.count else { return .int(-1) }
            return .int(Int32(me[from...].firstIndex(of: ch) ?? -1))
        }
        def(s, "substring", "(II)Ljava/lang/String;") { vm, a in
            let me = try npeCheck(vm, a.ref(0)).chars
            let b = Int(a.int(1)), e = Int(a.int(2))
            guard b >= 0, e <= me.count, b <= e else { throw vm.newThrowable("java/lang/StringIndexOutOfBoundsException") }
            return .ref(vm.makeString(chars: Array(me[b..<e])))
        }
        def(s, "substring", "(I)Ljava/lang/String;") { vm, a in
            let me = try npeCheck(vm, a.ref(0)).chars
            let b = Int(a.int(1))
            guard b >= 0, b <= me.count else { throw vm.newThrowable("java/lang/StringIndexOutOfBoundsException") }
            return .ref(vm.makeString(chars: Array(me[b...])))
        }
        def(s, "toLowerCase", "()Ljava/lang/String;") { vm, a in
            .ref(vm.makeString(try npeCheck(vm, a.ref(0)).string.lowercased()))
        }
        def(s, "toUpperCase", "()Ljava/lang/String;") { vm, a in
            .ref(vm.makeString(try npeCheck(vm, a.ref(0)).string.uppercased()))
        }
        def(s, "valueOf", "(I)Ljava/lang/String;", isStatic: true) { vm, a in .ref(vm.makeString(String(a.int(0)))) }

        let sb = defClass("java/lang/StringBuffer")
        sb.factory = { c in
            let i = Inst(c, fieldCount: 0, defaults: [])
            i.native = SBuf()
            return i
        }
        func box(_ vm: VM, _ a: [V]) throws -> SBuf {
            guard let b = (a.ref(0) as? Inst)?.native as? SBuf else { throw vm.newThrowable("java/lang/NullPointerException") }
            return b
        }
        def(sb, "<init>", "()V") { _, _ in .none }
        def(sb, "<init>", "(Ljava/lang/String;)V") { vm, a in
            try box(vm, a).chars = Array((a.str(1)?.string ?? "null").utf16); return .none
        }
        def(sb, "append", "(C)Ljava/lang/StringBuffer;") { vm, a in
            try box(vm, a).chars.append(UInt16(truncatingIfNeeded: a.int(1))); return a[0]
        }
        def(sb, "append", "(I)Ljava/lang/StringBuffer;") { vm, a in
            try box(vm, a).chars.append(contentsOf: String(a.int(1)).utf16); return a[0]
        }
        def(sb, "append", "(J)Ljava/lang/StringBuffer;") { vm, a in
            try box(vm, a).chars.append(contentsOf: String(a.long(1)).utf16); return a[0]
        }
        def(sb, "append", "(Ljava/lang/Object;)Ljava/lang/StringBuffer;") { vm, a in
            try box(vm, a).chars.append(contentsOf: vm.stringValue(a.ref(1)).utf16); return a[0]
        }
        def(sb, "append", "(Ljava/lang/String;)Ljava/lang/StringBuffer;") { vm, a in
            try box(vm, a).chars.append(contentsOf: vm.stringValue(a.ref(1)).utf16); return a[0]
        }
        def(sb, "charAt", "(I)C") { vm, a in
            let b = try box(vm, a); let i = Int(a.int(1))
            guard i >= 0, i < b.chars.count else { throw vm.newThrowable("java/lang/StringIndexOutOfBoundsException") }
            return .int(Int32(b.chars[i]))
        }
        def(sb, "delete", "(II)Ljava/lang/StringBuffer;") { vm, a in
            let b = try box(vm, a)
            let s = Int(a.int(1)); var e = Int(a.int(2))
            e = min(e, b.chars.count)
            guard s >= 0, s <= e else { throw vm.newThrowable("java/lang/StringIndexOutOfBoundsException") }
            b.chars.removeSubrange(s..<e)
            return a[0]
        }
        def(sb, "length", "()I") { vm, a in .int(Int32(try box(vm, a).chars.count)) }
        def(sb, "setCharAt", "(IC)V") { vm, a in
            let b = try box(vm, a); let i = Int(a.int(1))
            guard i >= 0, i < b.chars.count else { throw vm.newThrowable("java/lang/StringIndexOutOfBoundsException") }
            b.chars[i] = UInt16(truncatingIfNeeded: a.int(2))
            return .none
        }
        def(sb, "toString", "()Ljava/lang/String;") { vm, a in .ref(vm.makeString(chars: try box(vm, a).chars)) }
    }

    func replaceChars(_ s: JStr, with chars: [UInt16]) {
        // JStr.chars is immutable for safety; constructors go through this single door.
        s.chars = chars
    }

    // MARK: Throwables

    private func defineThrowables() {
        let t = defClass("java/lang/Throwable")
        t.isThrowable = true
        t.factory = { c in
            let i = Inst(c, fieldCount: c.instanceDefaults.count, defaults: c.instanceDefaults)
            i.native = ThrowInfo(message: nil)
            return i
        }
        def(t, "<init>", "()V") { _, _ in .none }
        def(t, "<init>", "(Ljava/lang/String;)V") { _, a in
            (a.ref(0) as? Inst)?.native = ThrowInfo(message: a.str(1)?.string); return .none
        }
        def(t, "getMessage", "()Ljava/lang/String;") { vm, a in
            if let m = ((a.ref(0) as? Inst)?.native as? ThrowInfo)?.message { return .ref(vm.makeString(m)) }
            return .null
        }
        def(t, "toString", "()Ljava/lang/String;") { vm, a in
            let name = a.ref(0)!.cls.name.replacingOccurrences(of: "/", with: ".")
            let m = ((a.ref(0) as? Inst)?.native as? ThrowInfo)?.message
            return .ref(vm.makeString(m == nil ? name : name + ": " + m!))
        }
        def(t, "printStackTrace", "()V") { vm, a in
            vm.host?.log("[java] " + vm.stringValue(a.ref(0))); return .none
        }
        let hierarchy: [(String, String)] = [
            ("java/lang/Exception", "java/lang/Throwable"),
            ("java/lang/Error", "java/lang/Throwable"),
            ("java/lang/RuntimeException", "java/lang/Exception"),
            ("java/lang/NullPointerException", "java/lang/RuntimeException"),
            ("java/lang/IndexOutOfBoundsException", "java/lang/RuntimeException"),
            ("java/lang/ArrayIndexOutOfBoundsException", "java/lang/IndexOutOfBoundsException"),
            ("java/lang/StringIndexOutOfBoundsException", "java/lang/IndexOutOfBoundsException"),
            ("java/lang/ArithmeticException", "java/lang/RuntimeException"),
            ("java/lang/ClassCastException", "java/lang/RuntimeException"),
            ("java/lang/NegativeArraySizeException", "java/lang/RuntimeException"),
            ("java/lang/IllegalArgumentException", "java/lang/RuntimeException"),
            ("java/lang/IllegalStateException", "java/lang/RuntimeException"),
            ("java/lang/ArrayStoreException", "java/lang/RuntimeException"),
            ("java/lang/SecurityException", "java/lang/RuntimeException"),
            ("java/lang/InterruptedException", "java/lang/Exception"),
            ("java/io/IOException", "java/lang/Exception"),
            ("java/io/EOFException", "java/io/IOException"),
            ("java/lang/OutOfMemoryError", "java/lang/Error"),
            ("java/lang/StackOverflowError", "java/lang/Error"),
            ("javax/microedition/midlet/MIDletStateChangeException", "java/lang/Exception"),
            ("javax/microedition/rms/RecordStoreException", "java/lang/Exception"),
            ("javax/microedition/rms/RecordStoreNotFoundException", "javax/microedition/rms/RecordStoreException"),
            ("javax/microedition/media/MediaException", "java/lang/Exception"),
        ]
        for (name, sup) in hierarchy {
            let c = defClass(name, sup: sup)
            def(c, "<init>", "()V") { _, _ in .none }
            def(c, "<init>", "(Ljava/lang/String;)V") { _, a in
                (a.ref(0) as? Inst)?.native = ThrowInfo(message: a.str(1)?.string); return .none
            }
        }
    }

    // MARK: Misc java.lang / java.util

    private func defineMisc() {
        let integer = defClass("java/lang/Integer")
        integer.factory = { c in
            let i = Inst(c, fieldCount: 0, defaults: [])
            i.native = IntBox(0)
            return i
        }
        def(integer, "<init>", "(I)V") { _, a in
            ((a.ref(0) as? Inst)?.native as? IntBox)?.v = a.int(1); return .none
        }
        def(integer, "intValue", "()I") { _, a in .int(((a.ref(0) as? Inst)?.native as? IntBox)?.v ?? 0) }
        def(integer, "byteValue", "()B") { _, a in
            .int(Int32(Int8(truncatingIfNeeded: ((a.ref(0) as? Inst)?.native as? IntBox)?.v ?? 0)))
        }

        let math = defClass("java/lang/Math")
        def(math, "abs", "(I)I", isStatic: true) { _, a in .int(a.int(0) < 0 ? 0 &- a.int(0) : a.int(0)) }
        def(math, "abs", "(J)J", isStatic: true) { _, a in .long(a.long(0) < 0 ? 0 &- a.long(0) : a.long(0)) }
        def(math, "max", "(II)I", isStatic: true) { _, a in .int(max(a.int(0), a.int(1))) }
        def(math, "min", "(II)I", isStatic: true) { _, a in .int(min(a.int(0), a.int(1))) }

        let runtime = defClass("java/lang/Runtime")
        def(runtime, "getRuntime", "()Ljava/lang/Runtime;", isStatic: true) { vm, _ in
            .ref(vm.runtimeInstance)
        }
        def(runtime, "totalMemory", "()J") { _, _ in .long(8 * 1024 * 1024) }
        def(runtime, "freeMemory", "()J") { _, _ in .long(4 * 1024 * 1024) }
        def(runtime, "gc", "()V") { _, _ in .none }
        runtimeInstance = Inst(runtime, fieldCount: 0, defaults: [])

        let printStream = defClass("java/io/PrintStream")
        def(printStream, "println", "(Ljava/lang/String;)V") { vm, a in
            vm.host?.log("[out] " + vm.stringValue(a.ref(1))); return .none
        }
        let system = defClass("java/lang/System")
        system.staticSlots["out:Ljava/io/PrintStream;"] = 0
        system.statics = [.ref(Inst(printStream, fieldCount: 0, defaults: []))]
        def(system, "arraycopy", "(Ljava/lang/Object;ILjava/lang/Object;II)V", isStatic: true) { vm, a in
            guard let src = a.arr(0), let dst = a.arr(2) else { throw vm.newThrowable("java/lang/NullPointerException") }
            let sp = Int(a.int(1)), dp = Int(a.int(3)), n = Int(a.int(4))
            guard sp >= 0, dp >= 0, n >= 0, sp + n <= src.count, dp + n <= dst.count else {
                throw vm.newThrowable("java/lang/ArrayIndexOutOfBoundsException")
            }
            guard src.kind == dst.kind else { throw vm.newThrowable("java/lang/ArrayStoreException") }
            switch src.kind {
            case .bool, .byte: copy(&dst.b, dp, src.b, sp, n, same: src === dst)
            case .short: copy(&dst.s, dp, src.s, sp, n, same: src === dst)
            case .char: copy(&dst.c, dp, src.c, sp, n, same: src === dst)
            case .int, .float: copy(&dst.i, dp, src.i, sp, n, same: src === dst)
            case .long, .double: copy(&dst.l, dp, src.l, sp, n, same: src === dst)
            case .ref: copy(&dst.r, dp, src.r, sp, n, same: src === dst)
            }
            return .none
        }
        def(system, "currentTimeMillis", "()J", isStatic: true) { _, _ in
            .long(Int64(Date().timeIntervalSince1970 * 1000))
        }
        def(system, "gc", "()V", isStatic: true) { _, _ in .none }

        let thread = defClass("java/lang/Thread", ifaces: ["java/lang/Runnable"])
        thread.factory = { c in
            let i = Inst(c, fieldCount: c.instanceDefaults.count, defaults: c.instanceDefaults)
            i.native = ThreadBox()
            return i
        }
        def(thread, "<init>", "()V") { _, _ in .none }
        def(thread, "<init>", "(Ljava/lang/Runnable;)V") { _, a in
            ((a.ref(0) as? Inst)?.native as? ThreadBox)?.runnable = a.ref(1); return .none
        }
        def(thread, "run", "()V") { vm, a in
            if let r = ((a.ref(0) as? Inst)?.native as? ThreadBox)?.runnable {
                _ = try vm.invokeVirtual(r, name: "run", desc: "()V")
            }
            return .none
        }
        def(thread, "start", "()V") { vm, a in
            guard let me = a.ref(0) as? Inst, let box = me.native as? ThreadBox, !box.started else { return .none }
            box.started = true
            vm.spawn(me)
            return .none
        }
        def(thread, "sleep", "(J)V", isStatic: true) { vm, a in
            let ms = max(0, a.long(0))
            vm.unlocked { Thread.sleep(forTimeInterval: Double(ms) / 1000.0) }
            return .none
        }
        def(thread, "yield", "()V", isStatic: true) { vm, _ in
            vm.unlocked { Thread.sleep(forTimeInterval: 0.0005) }
            return .none
        }

        let hashtable = defClass("java/util/Hashtable")
        hashtable.factory = { c in
            let i = Inst(c, fieldCount: c.instanceDefaults.count, defaults: c.instanceDefaults)
            i.native = HashBox()
            return i
        }
        def(hashtable, "<init>", "()V") { _, _ in .none }
        def(hashtable, "get", "(Ljava/lang/Object;)Ljava/lang/Object;") { vm, a in
            guard let k = a.ref(1) else { throw vm.newThrowable("java/lang/NullPointerException") }
            let box = (a.ref(0) as? Inst)?.native as? HashBox
            if let v = box?.map[HKey(obj: k)] { return .ref(v) }
            return .null
        }
        def(hashtable, "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;") { vm, a in
            guard let k = a.ref(1), let v = a.ref(2) else { throw vm.newThrowable("java/lang/NullPointerException") }
            let box = (a.ref(0) as? Inst)?.native as? HashBox
            let old = box?.map[HKey(obj: k)] ?? nil
            box?.map[HKey(obj: k)] = v
            return .ref(old)
        }

        let random = defClass("java/util/Random")
        random.factory = { c in
            let i = Inst(c, fieldCount: c.instanceDefaults.count, defaults: c.instanceDefaults)
            i.native = JRandom(seed: Int64(Date().timeIntervalSince1970 * 1000))
            return i
        }
        def(random, "<init>", "(J)V") { _, a in
            (a.ref(0) as? Inst)?.native = JRandom(seed: a.long(1)); return .none
        }
        def(random, "<init>", "()V") { _, _ in .none }
        def(random, "nextInt", "()I") { _, a in
            .int(((a.ref(0) as? Inst)?.native as? JRandom)?.next(32) ?? 0)
        }
        def(random, "nextInt", "(I)I") { _, a in
            .int(((a.ref(0) as? Inst)?.native as? JRandom)?.nextInt(a.int(1)) ?? 0)
        }

        def(classClass, "getResourceAsStream", "(Ljava/lang/String;)Ljava/io/InputStream;") { vm, a in
            guard let path = a.str(1)?.string else { throw vm.newThrowable("java/lang/NullPointerException") }
            guard let data = vm.resources.data(for: path) else { return .null }
            let s = Inst(vm.classes["java/io/ByteArrayInputStream"]!, fieldCount: 0, defaults: [])
            s.native = StreamBox(data)
            return .ref(s)
        }
    }

    // MARK: Streams

    private func defineStreams() {
        let input = defClass("java/io/InputStream")
        input.factory = { c in
            let i = Inst(c, fieldCount: c.instanceDefaults.count, defaults: c.instanceDefaults)
            i.native = StreamBox([])
            return i
        }
        func sbox(_ vm: VM, _ a: [V]) throws -> StreamBox {
            guard let b = (a.ref(0) as? Inst)?.native as? StreamBox else { throw vm.newThrowable("java/lang/NullPointerException") }
            return b
        }
        def(input, "close", "()V") { _, _ in .none }
        def(input, "read", "()I") { vm, a in
            let b = try sbox(vm, a)
            guard b.pos < b.data.count else { return .int(-1) }
            defer { b.pos += 1 }
            return .int(Int32(b.data[b.pos]))
        }
        func readInto(_ vm: VM, _ a: [V], _ arr: JArr, _ off: Int, _ len: Int) throws -> V {
            let b = try sbox(vm, a)
            guard off >= 0, len >= 0, off + len <= arr.count else { throw vm.newThrowable("java/lang/IndexOutOfBoundsException") }
            if len == 0 { return .int(0) }
            guard b.pos < b.data.count else { return .int(-1) }
            let n = min(len, b.data.count - b.pos)
            for k in 0..<n { arr.b[off + k] = Int8(bitPattern: b.data[b.pos + k]) }
            b.pos += n
            return .int(Int32(n))
        }
        def(input, "read", "([B)I") { vm, a in
            guard let arr = a.arr(1) else { throw vm.newThrowable("java/lang/NullPointerException") }
            return try readInto(vm, a, arr, 0, arr.count)
        }
        def(input, "read", "([BII)I") { vm, a in
            guard let arr = a.arr(1) else { throw vm.newThrowable("java/lang/NullPointerException") }
            return try readInto(vm, a, arr, Int(a.int(2)), Int(a.int(3)))
        }
        def(input, "skip", "(J)J") { vm, a in
            let b = try sbox(vm, a)
            let n = Int(max(0, min(a.long(1), Int64(b.data.count - b.pos))))
            b.pos += n
            return .long(Int64(n))
        }
        def(input, "available", "()I") { vm, a in
            let b = try sbox(vm, a); return .int(Int32(b.data.count - b.pos))
        }
        let bais = defClass("java/io/ByteArrayInputStream", sup: "java/io/InputStream")
        def(bais, "<init>", "([B)V") { vm, a in
            guard let arr = a.arr(1), let me = a.ref(0) as? Inst else { throw vm.newThrowable("java/lang/NullPointerException") }
            me.native = StreamBox(arr.b.map { UInt8(bitPattern: $0) })
            return .none
        }
    }
}

private func copy<T>(_ dst: inout [T], _ dp: Int, _ src: [T], _ sp: Int, _ n: Int, same: Bool) {
    if n == 0 { return }
    let slice = Array(src[sp..<(sp + n)]) // handles overlapping ranges like the JVM
    for k in 0..<n { dst[dp + k] = slice[k] }
}
