import Foundation

extension VM {
    /// Call `m` with already laid-out argument slots (long = value + `.top`).
    func invoke(_ m: Method, _ args: [V]) throws -> V {
        if let native = m.native {
            return try native(self, args)
        }
        guard !m.code.isEmpty else {
            throw VMError(description: "AbstractMethodError: \(m.cls.name).\(m.name)\(m.desc)")
        }
        if !watchedCalls.isEmpty, watchedCalls.contains(m.cls.name + "." + m.name) {
            let shown = args.map { v -> String in if case .int(let i) = v { return String(i) }; if case .long(let l) = v { return "\(l)L" }; return "_" }
            host?.log("[call] \(m.cls.name).\(m.name)\(m.desc) \(shown)")
        }
        depth += 1
        if traceEnabled { callStack.append(m.cls.name + "." + m.name) }
        defer {
            depth -= 1
            if traceEnabled { callStack.removeLast() }
        }
        if depth > 900 { throw newThrowable("java/lang/StackOverflowError") }

        var syncObj: Obj?
        if m.isSynchronized {
            if m.isStatic {
                syncObj = classObject(m.cls)
            } else if case .ref(let o)? = args.first { syncObj = o }
            if let s = syncObj { monitorEnter(s) }
        }
        defer { if let s = syncObj { monitorExit(s) } }

        return try m.code.withUnsafeBufferPointer { code in
            try run(m, code, args)
        }
    }

    func classObject(_ c: JClass) -> Inst {
        if let o = classObjects[ObjectIdentifier(c)] { return o }
        let o = Inst(classClass, fieldCount: 0, defaults: [])
        o.native = c
        classObjects[ObjectIdentifier(c)] = o
        return o
    }

    private func run(_ m: Method, _ code: UnsafeBufferPointer<UInt8>, _ args: [V]) throws -> V {
        let cls = m.cls
        var locals = [V](repeating: .top, count: max(m.maxLocals, args.count))
        for i in 0..<args.count { locals[i] = args[i] }
        var stack = [V](repeating: .top, count: m.maxStack + 2)
        var sp = 0
        var pc = 0
        var opPC = 0

        @inline(__always) func u1(_ at: Int) -> Int { Int(code[at]) }
        @inline(__always) func s1(_ at: Int) -> Int { Int(Int8(bitPattern: code[at])) }
        @inline(__always) func u2(_ at: Int) -> Int { (Int(code[at]) << 8) | Int(code[at + 1]) }
        @inline(__always) func s2(_ at: Int) -> Int { Int(Int16(bitPattern: UInt16(u2(at)))) }
        @inline(__always) func s4(_ at: Int) -> Int {
            Int(Int32(bitPattern: (UInt32(code[at]) << 24) | (UInt32(code[at + 1]) << 16)
                      | (UInt32(code[at + 2]) << 8) | UInt32(code[at + 3])))
        }

        @inline(__always) func popInt() -> Int32 {
            sp -= 1
            if case .int(let v) = stack[sp] { return v }
            return 0
        }
        @inline(__always) func popLong() -> Int64 {
            sp -= 2
            if case .long(let v) = stack[sp] { return v }
            return 0
        }
        @inline(__always) func popRef() -> Obj? {
            sp -= 1
            if case .ref(let o) = stack[sp] { return o }
            return nil
        }
        @inline(__always) func pushInt(_ v: Int32) { stack[sp] = .int(v); sp += 1 }
        @inline(__always) func pushLong(_ v: Int64) { stack[sp] = .long(v); stack[sp + 1] = .top; sp += 2 }
        @inline(__always) func pushRef(_ o: Obj?) { stack[sp] = .ref(o); sp += 1 }

        func localInt(_ i: Int) -> Int32 { if case .int(let v) = locals[i] { return v }; return 0 }
        func localLong(_ i: Int) -> Int64 { if case .long(let v) = locals[i] { return v }; return 0 }
        func localRef(_ i: Int) -> Obj? { if case .ref(let o) = locals[i] { return o }; return nil }

        func npe() -> JavaThrow { newThrowable("java/lang/NullPointerException") }
        func aioobe(_ i: Int32) -> JavaThrow { newThrowable("java/lang/ArrayIndexOutOfBoundsException", "\(i)") }

        func arrayFor(_ o: Obj?) throws -> JArr {
            guard let o = o else { throw npe() }
            guard let a = o as? JArr else { throw VMError(description: "not an array") }
            return a
        }

        func pushResult(_ r: V, _ kind: Character) {
            switch kind {
            case "V": break
            case "J":
                if case .long(let v) = r { pushLong(v) } else { pushLong(0) }
            default: stack[sp] = r; sp += 1
            }
        }

        func invokeTarget(_ target: Method, argSlots: Int) throws {
            let base = sp - argSlots
            let callArgs = Array(stack[base..<sp])
            sp = base
            let r = try invoke(target, callArgs)
            pushResult(r, target.returnKind)
        }

        func resolveMethod(_ idx: Int) throws -> Method {
            if let m = cls.methodCache[idx] { return m }
            let ref = try cls.file!.memberRef(idx)
            let c = try findClass(ref.cls)
            guard let found = c.lookup(key(ref.name, ref.desc)) else {
                throw VMError(description: "NoSuchMethodError: \(ref.cls).\(ref.name)\(ref.desc)")
            }
            cls.methodCache[idx] = found
            return found
        }

        func resolveInstanceField(_ idx: Int) throws -> Int {
            if let f = cls.fieldCache[idx] { return f.slot }
            let ref = try cls.file!.memberRef(idx)
            let c = try findClass(ref.cls)
            guard let slot = instanceSlot(in: c, name: ref.name, desc: ref.desc) else {
                throw VMError(description: "NoSuchFieldError: \(ref.cls).\(ref.name)")
            }
            cls.fieldCache[idx] = (c, slot)
            return slot
        }

        func resolveStaticField(_ idx: Int) throws -> (cls: JClass, slot: Int) {
            if let f = cls.fieldCache[idx] { return f }
            let ref = try cls.file!.memberRef(idx)
            let c = try findClass(ref.cls)
            let f = try staticField(in: c, name: ref.name, desc: ref.desc)
            cls.fieldCache[idx] = f
            return f
        }

        func resolveClass(_ idx: Int) throws -> JClass {
            if let c = cls.classCache[idx] { return c }
            let name = try cls.file!.className(idx) ?? "java/lang/Object"
            let c = try findClass(name)
            cls.classCache[idx] = c
            return c
        }

        func newArray(kind: ArrKind, count: Int32) throws -> JArr {
            if count < 0 { throw newThrowable("java/lang/NegativeArraySizeException") }
            return JArr(arrayClass, kind: kind, count: Int(count))
        }

        func makeMulti(_ desc: Substring, _ dims: [Int32], _ level: Int) throws -> JArr {
            let element = desc.dropFirst()
            let n = dims[level]
            if level == dims.count - 1 {
                let kind: ArrKind
                switch element.first {
                case "L", "[": kind = .ref
                default: kind = ArrKind(rawValue: element.first ?? "I") ?? .int
                }
                return try newArray(kind: kind, count: n)
            }
            let outer = try newArray(kind: .ref, count: n)
            for i in 0..<Int(n) { outer.r[i] = try makeMulti(element, dims, level + 1) }
            return outer
        }

        func instanceOf(_ o: Obj, _ idx: Int) throws -> Bool {
            let name = try cls.file!.className(idx) ?? "java/lang/Object"
            if name.hasPrefix("[") { return o is JArr }
            if o is JArr { return name == "java/lang/Object" }
            let c = try findClass(name)
            return o.cls.isSubclass(of: c)
        }

        var yieldCounter = 0

        while true {
            do {
                while true {
                    opPC = pc
                    let op = Int(code[pc])
                    pc += 1
                    switch op {
                    case 0: break
                    case 1: pushRef(nil)
                    case 2...8: pushInt(Int32(op - 3))
                    case 9, 10: pushLong(Int64(op - 9))
                    case 16: pushInt(Int32(s1(pc))); pc += 1
                    case 17: pushInt(Int32(s2(pc))); pc += 2
                    case 18, 19:
                        let idx: Int
                        if op == 18 { idx = u1(pc); pc += 1 } else { idx = u2(pc); pc += 2 }
                        switch cls.file!.pool[idx] {
                        case .int(let v): pushInt(v)
                        case .string(let ui):
                            if let s = cls.stringCache[idx] { pushRef(s) } else {
                                let s = intern(try cls.file!.utf8(ui))
                                cls.stringCache[idx] = s
                                pushRef(s)
                            }
                        default: throw VMError(description: "unsupported ldc in \(cls.name).\(m.name)")
                        }
                    case 20:
                        let idx = u2(pc); pc += 2
                        if case .long(let v) = cls.file!.pool[idx] { pushLong(v) }
                        else { throw VMError(description: "unsupported ldc2_w") }

                    // loads
                    case 21: pushInt(localInt(u1(pc))); pc += 1
                    case 22: pushLong(localLong(u1(pc))); pc += 1
                    case 25: pushRef(localRef(u1(pc))); pc += 1
                    case 26...29: pushInt(localInt(op - 26))
                    case 30...33: pushLong(localLong(op - 30))
                    case 42...45: pushRef(localRef(op - 42))
                    case 46: // iaload
                        let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        pushInt(a.i[Int(i)])
                    case 47:
                        let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        pushLong(a.l[Int(i)])
                    case 50:
                        let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        pushRef(a.r[Int(i)])
                    case 51:
                        let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        pushInt(Int32(a.b[Int(i)]))
                    case 52:
                        let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        pushInt(Int32(a.c[Int(i)]))
                    case 53:
                        let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        pushInt(Int32(a.s[Int(i)]))

                    // stores
                    case 54: locals[u1(pc)] = .int(popInt()); pc += 1
                    case 55:
                        let i = u1(pc); pc += 1
                        locals[i] = .long(popLong()); locals[i + 1] = .top
                    case 58: locals[u1(pc)] = .ref(popRef()); pc += 1
                    case 59...62: locals[op - 59] = .int(popInt())
                    case 63...66:
                        let i = op - 63
                        locals[i] = .long(popLong()); locals[i + 1] = .top
                    case 75...78: locals[op - 75] = .ref(popRef())
                    case 79:
                        let v = popInt(); let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        a.i[Int(i)] = v
                    case 80:
                        let v = popLong(); let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        a.l[Int(i)] = v
                    case 83:
                        let v = popRef(); let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        a.r[Int(i)] = v
                    case 84:
                        let v = popInt(); let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        a.b[Int(i)] = Int8(truncatingIfNeeded: v)
                    case 85:
                        let v = popInt(); let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        a.c[Int(i)] = UInt16(truncatingIfNeeded: v)
                    case 86:
                        let v = popInt(); let i = popInt(); let a = try arrayFor(popRef())
                        guard i >= 0, Int(i) < a.count else { throw aioobe(i) }
                        a.s[Int(i)] = Int16(truncatingIfNeeded: v)

                    // stack manipulation
                    case 87: sp -= 1
                    case 88: sp -= 2
                    case 89: stack[sp] = stack[sp - 1]; sp += 1
                    case 90:
                        let v1 = stack[sp - 1], v2 = stack[sp - 2]
                        stack[sp - 2] = v1; stack[sp - 1] = v2; stack[sp] = v1; sp += 1
                    case 91:
                        let v1 = stack[sp - 1], v2 = stack[sp - 2], v3 = stack[sp - 3]
                        stack[sp - 3] = v1; stack[sp - 2] = v3; stack[sp - 1] = v2; stack[sp] = v1; sp += 1
                    case 92:
                        stack[sp] = stack[sp - 2]; stack[sp + 1] = stack[sp - 1]; sp += 2
                    case 93:
                        let v1 = stack[sp - 1], v2 = stack[sp - 2], v3 = stack[sp - 3]
                        stack[sp - 3] = v2; stack[sp - 2] = v1; stack[sp - 1] = v3
                        stack[sp] = v2; stack[sp + 1] = v1; sp += 2
                    case 94:
                        let v1 = stack[sp - 1], v2 = stack[sp - 2], v3 = stack[sp - 3], v4 = stack[sp - 4]
                        stack[sp - 4] = v2; stack[sp - 3] = v1; stack[sp - 2] = v4; stack[sp - 1] = v3
                        stack[sp] = v2; stack[sp + 1] = v1; sp += 2
                    case 95:
                        let v1 = stack[sp - 1]; stack[sp - 1] = stack[sp - 2]; stack[sp - 2] = v1

                    // int arithmetic
                    case 96: let b = popInt(); let a = popInt(); pushInt(a &+ b)
                    case 97: let b = popLong(); let a = popLong(); pushLong(a &+ b)
                    case 100: let b = popInt(); let a = popInt(); pushInt(a &- b)
                    case 101: let b = popLong(); let a = popLong(); pushLong(a &- b)
                    case 104: let b = popInt(); let a = popInt(); pushInt(a &* b)
                    case 105: let b = popLong(); let a = popLong(); pushLong(a &* b)
                    case 108:
                        let b = popInt(); let a = popInt()
                        if b == 0 { throw newThrowable("java/lang/ArithmeticException", "/ by zero") }
                        pushInt(b == -1 ? 0 &- a : a / b)
                    case 109:
                        let b = popLong(); let a = popLong()
                        if b == 0 { throw newThrowable("java/lang/ArithmeticException", "/ by zero") }
                        pushLong(b == -1 ? 0 &- a : a / b)
                    case 112:
                        let b = popInt(); let a = popInt()
                        if b == 0 { throw newThrowable("java/lang/ArithmeticException", "/ by zero") }
                        pushInt(b == -1 ? 0 : a % b)
                    case 113:
                        let b = popLong(); let a = popLong()
                        if b == 0 { throw newThrowable("java/lang/ArithmeticException", "/ by zero") }
                        pushLong(b == -1 ? 0 : a % b)
                    case 116: pushInt(0 &- popInt())
                    case 117: pushLong(0 &- popLong())
                    case 120: let b = popInt(); let a = popInt(); pushInt(a &<< (b & 31))
                    case 121: let b = popInt(); let a = popLong(); pushLong(a &<< Int64(b & 63))
                    case 122: let b = popInt(); let a = popInt(); pushInt(a &>> (b & 31))
                    case 123: let b = popInt(); let a = popLong(); pushLong(a &>> Int64(b & 63))
                    case 124:
                        let b = popInt(); let a = popInt()
                        pushInt(Int32(bitPattern: UInt32(bitPattern: a) >> UInt32(b & 31)))
                    case 125:
                        let b = popInt(); let a = popLong()
                        pushLong(Int64(bitPattern: UInt64(bitPattern: a) >> UInt64(b & 63)))
                    case 126: let b = popInt(); let a = popInt(); pushInt(a & b)
                    case 127: let b = popLong(); let a = popLong(); pushLong(a & b)
                    case 128: let b = popInt(); let a = popInt(); pushInt(a | b)
                    case 129: let b = popLong(); let a = popLong(); pushLong(a | b)
                    case 130: let b = popInt(); let a = popInt(); pushInt(a ^ b)
                    case 131: let b = popLong(); let a = popLong(); pushLong(a ^ b)
                    case 132:
                        let idx = u1(pc); let inc = s1(pc + 1); pc += 2
                        locals[idx] = .int(localInt(idx) &+ Int32(inc))

                    // conversions
                    case 133: pushLong(Int64(popInt()))
                    case 136: pushInt(Int32(truncatingIfNeeded: popLong()))
                    case 145: pushInt(Int32(Int8(truncatingIfNeeded: popInt())))
                    case 146: pushInt(Int32(UInt16(truncatingIfNeeded: popInt())))
                    case 147: pushInt(Int32(Int16(truncatingIfNeeded: popInt())))
                    case 148:
                        let b = popLong(); let a = popLong()
                        pushInt(a > b ? 1 : (a == b ? 0 : -1))

                    // branches
                    case 153...158:
                        let v = popInt()
                        let take: Bool
                        switch op {
                        case 153: take = v == 0
                        case 154: take = v != 0
                        case 155: take = v < 0
                        case 156: take = v >= 0
                        case 157: take = v > 0
                        default: take = v <= 0
                        }
                        if take { pc = opPC + s2(pc) } else { pc += 2 }
                    case 159...164:
                        let b = popInt(); let a = popInt()
                        let take: Bool
                        switch op {
                        case 159: take = a == b
                        case 160: take = a != b
                        case 161: take = a < b
                        case 162: take = a >= b
                        case 163: take = a > b
                        default: take = a <= b
                        }
                        if take { pc = opPC + s2(pc) } else { pc += 2 }
                    case 165, 166:
                        let b = popRef(); let a = popRef()
                        let same = a === b
                        if (op == 165) == same { pc = opPC + s2(pc) } else { pc += 2 }
                    case 167:
                        let off = s2(pc)
                        if off < 0 { yieldCounter += 1 }
                        pc = opPC + off
                    case 198, 199:
                        let r = popRef()
                        if (op == 198) == (r == nil) { pc = opPC + s2(pc) } else { pc += 2 }
                    case 200: pc = opPC + s4(pc)
                    case 170:
                        let idx = popInt()
                        var p = (pc + 3) & ~3
                        let def = s4(p); let low = s4(p + 4); let high = s4(p + 8)
                        p += 12
                        if Int(idx) < low || Int(idx) > high { pc = opPC + def }
                        else { pc = opPC + s4(p + (Int(idx) - low) * 4) }
                    case 171:
                        let key = popInt()
                        var p = (pc + 3) & ~3
                        let def = s4(p); let n = s4(p + 4)
                        p += 8
                        var target = def
                        var lo = 0, hi = n - 1
                        while lo <= hi {
                            let mid = (lo + hi) / 2
                            let k = s4(p + mid * 8)
                            if Int(key) == k { target = s4(p + mid * 8 + 4); break }
                            if Int(key) < k { hi = mid - 1 } else { lo = mid + 1 }
                        }
                        pc = opPC + target

                    // returns
                    case 172: return .int(popInt())
                    case 173: return .long(popLong())
                    case 176: return .ref(popRef())
                    case 177: return .none

                    // fields
                    case 178:
                        let f = try resolveStaticField(u2(pc)); pc += 2
                        try ensureInitialized(f.cls)
                        let v = f.cls.statics[f.slot]
                        if case .long = v { stack[sp] = v; stack[sp + 1] = .top; sp += 2 }
                        else { stack[sp] = v; sp += 1 }
                    case 179:
                        let f = try resolveStaticField(u2(pc)); pc += 2
                        try ensureInitialized(f.cls)
                        if case .long = f.cls.statics[f.slot] { f.cls.statics[f.slot] = .long(popLong()) }
                        else { sp -= 1; f.cls.statics[f.slot] = stack[sp] }
                    case 180:
                        let slot = try resolveInstanceField(u2(pc)); pc += 2
                        guard let o = popRef() else { throw npe() }
                        guard let inst = o as? Inst else { throw VMError(description: "getfield on non-instance") }
                        let v = inst.fields[slot]
                        if case .long = v { stack[sp] = v; stack[sp + 1] = .top; sp += 2 }
                        else { stack[sp] = v; sp += 1 }
                    case 181:
                        let slot = try resolveInstanceField(u2(pc)); pc += 2
                        let isLong: Bool
                        if case .top = stack[sp - 1] { isLong = true } else { isLong = false }
                        let value: V
                        if isLong { value = .long(popLong()) } else { sp -= 1; value = stack[sp] }
                        guard let o = popRef() else { throw npe() }
                        guard let inst = o as? Inst else { throw VMError(description: "putfield on non-instance") }
                        inst.fields[slot] = value

                    // invocations
                    case 182, 185:
                        let idx = u2(pc)
                        pc += (op == 185) ? 4 : 2
                        let declared = try resolveMethod(idx)
                        let base = sp - declared.argSlots
                        guard case .ref(let recv) = stack[base], let receiver = recv else { throw npe() }
                        let target = receiver.cls.lookup(declared.key) ?? declared
                        try invokeTarget(target, argSlots: declared.argSlots)
                        yieldCounter += 1
                    case 183:
                        let declared = try resolveMethod(u2(pc)); pc += 2
                        let base = sp - declared.argSlots
                        guard case .ref(let recv) = stack[base], recv != nil else { throw npe() }
                        try invokeTarget(declared, argSlots: declared.argSlots)
                    case 184:
                        let declared = try resolveMethod(u2(pc)); pc += 2
                        try ensureInitialized(declared.cls)
                        try invokeTarget(declared, argSlots: declared.argSlots)
                        yieldCounter += 1

                    // objects
                    case 187:
                        let c = try resolveClass(u2(pc)); pc += 2
                        try ensureInitialized(c)
                        pushRef(instantiate(c))
                    case 188:
                        let t = u1(pc); pc += 1
                        let n = popInt()
                        let kind: ArrKind
                        switch t {
                        case 4: kind = .bool
                        case 5: kind = .char
                        case 6: kind = .float
                        case 7: kind = .double
                        case 8: kind = .byte
                        case 9: kind = .short
                        case 10: kind = .int
                        default: kind = .long
                        }
                        pushRef(try newArray(kind: kind, count: n))
                    case 189:
                        pc += 2
                        pushRef(try newArray(kind: .ref, count: popInt()))
                    case 190:
                        guard let o = popRef() else { throw npe() }
                        pushInt(Int32((o as? JArr)?.count ?? 0))
                    case 191:
                        guard let o = popRef() else { throw npe() }
                        guard let inst = o as? Inst else { throw VMError(description: "athrow non-instance") }
                        throw JavaThrow(obj: inst)
                    case 192:
                        let idx = u2(pc); pc += 2
                        if case .ref(let o) = stack[sp - 1], let obj = o {
                            if try !instanceOf(obj, idx) {
                                throw newThrowable("java/lang/ClassCastException")
                            }
                        }
                    case 193:
                        let idx = u2(pc); pc += 2
                        if let o = popRef() { pushInt(try instanceOf(o, idx) ? 1 : 0) } else { pushInt(0) }
                    case 194:
                        guard let o = popRef() else { throw npe() }
                        monitorEnter(o)
                    case 195:
                        guard let o = popRef() else { throw npe() }
                        monitorExit(o)
                    case 196:
                        let wop = u1(pc)
                        let idx = u2(pc + 1)
                        pc += 3
                        switch wop {
                        case 21: pushInt(localInt(idx))
                        case 22: pushLong(localLong(idx))
                        case 25: pushRef(localRef(idx))
                        case 54: locals[idx] = .int(popInt())
                        case 55: locals[idx] = .long(popLong()); locals[idx + 1] = .top
                        case 58: locals[idx] = .ref(popRef())
                        case 132:
                            let inc = s2(pc); pc += 2
                            locals[idx] = .int(localInt(idx) &+ Int32(inc))
                        default: throw VMError(description: "bad wide opcode \(wop)")
                        }
                    case 197:
                        let idx = u2(pc); let dimsN = u1(pc + 2); pc += 3
                        var dims = [Int32](repeating: 0, count: dimsN)
                        for d in stride(from: dimsN - 1, through: 0, by: -1) { dims[d] = popInt() }
                        let name = try cls.file!.className(idx) ?? "[I"
                        pushRef(try makeMulti(Substring(name), dims, 0))
                    default:
                        throw VMError(description: "unsupported opcode \(op) in \(cls.name).\(m.name)\(m.desc) at \(opPC)")
                    }

                    if yieldCounter > 2000 {
                        yieldCounter = 0
                        let savedDepth = depth
                        gil.unlock()
                        gil.lock()
                        depth = savedDepth
                    }
                }
            } catch let thrown as JavaThrow {
                var handled = false
                for e in m.exceptions where opPC >= e.start && opPC < e.end {
                    if e.catchType != 0 {
                        guard let ct = try? resolveClass(e.catchType), thrown.obj.cls.isSubclass(of: ct) else { continue }
                    }
                    sp = 0
                    pushRef(thrown.obj)
                    pc = e.handler
                    handled = true
                    break
                }
                if !handled { throw thrown }
            }
        }
    }

    func instantiate(_ c: JClass) -> Obj {
        var cur: JClass? = c
        while let k = cur {
            if let f = k.factory { return f(c) }
            cur = k.superclass
        }
        return Inst(c, fieldCount: c.instanceDefaults.count, defaults: c.instanceDefaults)
    }
}
