import Foundation

/// Where class files and game resources come from (an unpacked JAR directory).
public protocol ResourceProvider {
    func data(for path: String) -> [UInt8]?
}

public final class DirectoryResources: ResourceProvider {
    private let root: URL
    public init(root: URL) { self.root = root }

    public func data(for path: String) -> [UInt8]? {
        var p = path
        while p.hasPrefix("/") { p.removeFirst() }
        guard !p.contains("..") else { return nil }
        guard let d = try? Data(contentsOf: root.appendingPathComponent(p)) else { return nil }
        return [UInt8](d)
    }
}

/// Everything the runtime needs from the surrounding app. All methods may be called from
/// any thread; defaults do nothing so tests can ignore what they don't care about.
public protocol VMHost: AnyObject {
    func vibrate(milliseconds: Int)
    func audioCreate(data: [UInt8]) -> Int
    func audioStart(_ id: Int)
    func audioStop(_ id: Int)
    func audioClose(_ id: Int)
    func audioSetVolume(_ id: Int, level: Int)
    func openURL(_ url: String) -> Bool
    func exitRequested()
    func loadStore(_ name: String) -> [[UInt8]]?
    func saveStore(_ name: String, records: [[UInt8]])
    func log(_ text: String)
}

public extension VMHost {
    func vibrate(milliseconds: Int) {}
    func audioCreate(data: [UInt8]) -> Int { 0 }
    func audioStart(_ id: Int) {}
    func audioStop(_ id: Int) {}
    func audioClose(_ id: Int) {}
    func audioSetVolume(_ id: Int, level: Int) {}
    func openURL(_ url: String) -> Bool { false }
    func exitRequested() {}
    func loadStore(_ name: String) -> [[UInt8]]? { nil }
    func saveStore(_ name: String, records: [[UInt8]]) {}
    func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
}

public final class VM {
    let resources: ResourceProvider
    public weak var host: VMHost?

    var classes: [String: JClass] = [:]
    private var methodKeys: [String: Int] = [:]
    let gil = NSLock()
    private let monitorLock = NSLock()
    private var monitors: [ObjectIdentifier: (owner: ObjectIdentifier, count: Int)] = [:]
    private var internedStrings: [String: JStr] = [:]
    var stringClass: JClass!
    var objectClass: JClass!
    var arrayClass: JClass!
    var classClass: JClass!

    // MIDP state
    var midlet: Inst?
    var currentDisplayable: Inst?
    var screen = Bitmap(width: 128, height: 128)
    var depth = 0
    let traceEnabled = ProcessInfo.processInfo.environment["J2ME_TRACE"] != nil
    var callStack: [String] = []
    let watchedCalls: Set<String> = Set((ProcessInfo.processInfo.environment["J2ME_CALLS"] ?? "").split(separator: ",").map(String.init))
    var classObjects: [ObjectIdentifier: Inst] = [:]
    var runtimeInstance: Inst!
    var players: [Int: PlayerBox] = [:]
    var recordStores: [String: RecordBox] = [:]
    /// Called on the painting thread (lock held) with each finished ARGB frame.
    public var onFrame: (([UInt32], Int, Int) -> Void)?
    public var screenWidth: Int { screen.width }
    public var screenHeight: Int { screen.height }
    var needsPaint = false
    var manifest: [String: String] = [:]
    var random = SystemRandomSource()
    public var frameCounter = 0

    public init(resources: ResourceProvider, host: VMHost?, screenWidth: Int = 128, screenHeight: Int = 128) {
        self.resources = resources
        self.host = host
        screen = Bitmap(width: screenWidth, height: screenHeight)
        screen.fill(0xFF000000)
        defineBuiltins()
        loadManifest()
    }

    // MARK: Locking

    /// Run `body` while holding the interpreter lock (entry point for UI threads).
    public func withLock<T>(_ body: () throws -> T) rethrows -> T {
        gil.lock()
        defer { gil.unlock() }
        return try body()
    }

    func unlocked(_ body: () -> Void) {
        let saved = depth
        gil.unlock()
        body()
        gil.lock()
        depth = saved
    }

    func lockAcquire() { gil.lock() }
    func lockRelease() { gil.unlock() }

    func monitorEnter(_ o: Obj) {
        let id = ObjectIdentifier(o)
        let me = ObjectIdentifier(Thread.current)
        while true {
            monitorLock.lock()
            if let m = monitors[id] {
                if m.owner == me {
                    monitors[id] = (me, m.count + 1)
                    monitorLock.unlock()
                    return
                }
                monitorLock.unlock()
                unlocked { Thread.sleep(forTimeInterval: 0.001) }
            } else {
                monitors[id] = (me, 1)
                monitorLock.unlock()
                return
            }
        }
    }

    func monitorExit(_ o: Obj) {
        let id = ObjectIdentifier(o)
        monitorLock.lock()
        if let m = monitors[id] {
            if m.count <= 1 { monitors[id] = nil } else { monitors[id] = (m.owner, m.count - 1) }
        }
        monitorLock.unlock()
    }

    // MARK: Interning / strings

    func key(_ name: String, _ desc: String) -> Int {
        let k = name + ":" + desc
        if let v = methodKeys[k] { return v }
        let v = methodKeys.count + 1
        methodKeys[k] = v
        return v
    }

    func makeString(_ s: String) -> JStr {
        JStr(stringClass, chars: Array(s.utf16))
    }

    func makeString(chars: [UInt16]) -> JStr { JStr(stringClass, chars: chars) }

    func intern(_ s: String) -> JStr {
        if let e = internedStrings[s] { return e }
        let o = makeString(s)
        internedStrings[s] = o
        return o
    }

    // MARK: Classes

    func findClass(_ name: String) throws -> JClass {
        if let c = classes[name] { return c }
        if name.hasPrefix("[") { return arrayClass }
        guard let bytes = resources.data(for: name + ".class") else {
            throw VMError(description: "NoClassDefFoundError: \(name)")
        }
        let file = try ClassFile(data: bytes)
        let c = JClass(name: name)
        c.file = file
        classes[name] = c // register early for self-references
        if let sn = file.superName { c.superclass = try findClass(sn) }
        c.interfaces = try file.interfaces.map { try findClass($0) }
        c.isInterface = file.access & ClassFile.ACC_INTERFACE != 0
        c.isThrowable = c.superclass?.isThrowable ?? false

        // Instance layout continues after the superclass fields.
        var defaults = c.superclass?.instanceDefaults ?? []
        for f in file.fields {
            let d = defaultValue(f.desc)
            if f.access & ClassFile.ACC_STATIC != 0 {
                c.staticSlots[f.name + ":" + f.desc] = c.statics.count
                c.statics.append(d)
            } else {
                c.instanceSlots[f.name + ":" + f.desc] = defaults.count
                defaults.append(d)
            }
        }
        c.instanceDefaults = defaults

        for m in file.methods {
            let method = Method(cls: c, name: m.name, desc: m.desc, access: m.access, key: key(m.name, m.desc))
            method.maxStack = m.maxStack
            method.maxLocals = m.maxLocals
            method.code = m.code
            method.exceptions = m.exceptions
            c.methods[method.key] = method
        }
        return c
    }

    func defaultValue(_ desc: String) -> V {
        switch desc.first {
        case "J": return .long(0)
        case "L", "[": return .null
        default: return .int(0)
        }
    }

    func ensureInitialized(_ c: JClass) throws {
        if c.initialized || c.initializing { return }
        c.initializing = true
        if let s = c.superclass { try ensureInitialized(s) }
        if let clinit = c.methods[key("<clinit>", "()V")], c.file != nil {
            _ = try invoke(clinit, [])
        }
        c.initialized = true
        c.initializing = false
    }

    /// Finds an instance field slot by walking up from `c` (own class first).
    func instanceSlot(in c: JClass, name: String, desc: String) -> Int? {
        var cur: JClass? = c
        let k = name + ":" + desc
        while let cc = cur {
            if let s = cc.instanceSlots[k] { return s }
            cur = cc.superclass
        }
        return nil
    }

    func staticField(in c: JClass, name: String, desc: String) throws -> (cls: JClass, slot: Int) {
        var cur: JClass? = c
        let k = name + ":" + desc
        while let cc = cur {
            if let s = cc.staticSlots[k] { return (cc, s) }
            for i in cc.interfaces {
                if let s = i.staticSlots[k] { return (i, s) }
            }
            cur = cc.superclass
        }
        throw VMError(description: "NoSuchFieldError: \(c.name).\(name)")
    }

    // MARK: Exceptions

    func newThrowable(_ className: String, _ message: String? = nil) -> JavaThrow {
        let c = (try? findClass(className)) ?? classes["java/lang/RuntimeException"]!
        let o = Inst(c, fieldCount: c.instanceDefaults.count, defaults: c.instanceDefaults)
        var msg = message
        if traceEnabled { msg = (message ?? "") + " @ " + callStack.suffix(8).reversed().joined(separator: " < ") }
        o.native = ThrowInfo(message: msg)
        return JavaThrow(obj: o)
    }

    // MARK: Invocation helpers for natives

    func invokeVirtual(_ receiver: Obj, name: String, desc: String, args: [V] = []) throws -> V {
        guard let m = receiver.cls.lookup(key(name, desc)) else {
            throw VMError(description: "NoSuchMethodError: \(receiver.cls.name).\(name)\(desc)")
        }
        return try invoke(m, [.ref(receiver)] + args)
    }

    func hasOverride(_ receiver: Obj, name: String, desc: String) -> Method? {
        guard let m = receiver.cls.lookup(key(name, desc)), m.native == nil else { return nil }
        return m
    }

    // MARK: Manifest

    private func loadManifest() {
        guard let bytes = resources.data(for: "META-INF/MANIFEST.MF") else { return }
        let text = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r", with: "")
        for line in text.split(separator: "\n") {
            if let r = line.range(of: ": ") {
                manifest[String(line[line.startIndex..<r.lowerBound])] = String(line[r.upperBound...])
            }
        }
    }
}

final class ThrowInfo {
    let message: String?
    init(message: String?) { self.message = message }
}

/// Small deterministic-enough RNG for the VM itself (java.util.Random has its own class).
struct SystemRandomSource {
    var state: UInt64 = 0x9E3779B97F4A7C15
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}
