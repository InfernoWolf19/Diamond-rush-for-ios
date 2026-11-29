import Foundation

final class PlayerBox {
    var id = 0
    var state = 100
    var level = 100
}
final class RecordBox {
    let name: String
    var records: [[UInt8]]
    init(name: String, records: [[UInt8]]) { self.name = name; self.records = records }
}

extension VM {
    func graphicsObject(for ctx: GContext) -> Inst {
        let g = Inst(classes["javax/microedition/lcdui/Graphics"]!, fieldCount: 0, defaults: [])
        g.native = ctx
        return g
    }

    func imageObject(_ bmp: Bitmap) -> Inst {
        let i = Inst(classes["javax/microedition/lcdui/Image"]!, fieldCount: 0, defaults: [])
        i.native = bmp
        return i
    }

    func defineMIDP() {
        // --- MIDlet ---
        let midletCls = defClass("javax/microedition/midlet/MIDlet")
        def(midletCls, "<init>", "()V") { _, _ in .none }
        def(midletCls, "getAppProperty", "(Ljava/lang/String;)Ljava/lang/String;") { vm, a in
            guard let k = a.str(1)?.string, let v = vm.manifest[k] else { return .null }
            return .ref(vm.makeString(v))
        }
        def(midletCls, "notifyDestroyed", "()V") { vm, _ in vm.host?.exitRequested(); return .none }
        def(midletCls, "platformRequest", "(Ljava/lang/String;)Z") { vm, a in
            .int((vm.host?.openURL(a.str(1)?.string ?? "") ?? false) ? 1 : 0)
        }

        // --- Displayable / Canvas ---
        let displayable = defClass("javax/microedition/lcdui/Displayable")
        def(displayable, "getWidth", "()I") { vm, _ in .int(Int32(vm.screen.width)) }
        def(displayable, "getHeight", "()I") { vm, _ in .int(Int32(vm.screen.height)) }
        let canvas = defClass("javax/microedition/lcdui/Canvas", sup: "javax/microedition/lcdui/Displayable")
        def(canvas, "<init>", "()V") { _, _ in .none }
        def(canvas, "repaint", "()V") { vm, _ in vm.needsPaint = true; return .none }
        def(canvas, "serviceRepaints", "()V") { vm, _ in try vm.paintNow(); return .none }
        def(canvas, "setFullScreenMode", "(Z)V") { _, _ in .none }
        for (n, d) in [("keyPressed", "(I)V"), ("keyReleased", "(I)V"), ("keyRepeated", "(I)V"),
                       ("showNotify", "()V"), ("hideNotify", "()V")] {
            def(canvas, n, d) { _, _ in .none }
        }
        def(canvas, "paint", "(Ljavax/microedition/lcdui/Graphics;)V") { _, _ in .none }

        // --- Display ---
        let display = defClass("javax/microedition/lcdui/Display")
        let displayInstance = Inst(display, fieldCount: 0, defaults: [])
        def(display, "getDisplay", "(Ljavax/microedition/midlet/MIDlet;)Ljavax/microedition/lcdui/Display;", isStatic: true) { _, _ in
            .ref(displayInstance)
        }
        def(display, "setCurrent", "(Ljavax/microedition/lcdui/Displayable;)V") { vm, a in
            vm.currentDisplayable = a.inst(1)
            if let d = vm.currentDisplayable, let m = vm.hasOverride(d, name: "showNotify", desc: "()V") {
                _ = try vm.invoke(m, [.ref(d)])
            }
            vm.needsPaint = true
            return .none
        }
        def(display, "vibrate", "(I)Z") { vm, a in
            vm.host?.vibrate(milliseconds: Int(a.int(1))); return .int(1)
        }

        // --- Graphics ---
        let gfx = defClass("javax/microedition/lcdui/Graphics")
        func g(_ vm: VM, _ a: [V]) throws -> GContext {
            guard let c = (a.ref(0) as? Inst)?.native as? GContext else { throw vm.newThrowable("java/lang/NullPointerException") }
            return c
        }
        def(gfx, "setColor", "(I)V") { vm, a in try g(vm, a).setColor(rgb: a.int(1)); return .none }
        def(gfx, "setColor", "(III)V") { vm, a in
            try g(vm, a).setColor(r: Int(a.int(1)), g: Int(a.int(2)), b: Int(a.int(3))); return .none
        }
        def(gfx, "translate", "(II)V") { vm, a in
            let c = try g(vm, a); c.tx += Int(a.int(1)); c.ty += Int(a.int(2)); return .none
        }
        def(gfx, "setClip", "(IIII)V") { vm, a in
            try g(vm, a).setClip(x: Int(a.int(1)), y: Int(a.int(2)), w: Int(a.int(3)), h: Int(a.int(4))); return .none
        }
        def(gfx, "clipRect", "(IIII)V") { vm, a in
            try g(vm, a).clipRect(x: Int(a.int(1)), y: Int(a.int(2)), w: Int(a.int(3)), h: Int(a.int(4))); return .none
        }
        def(gfx, "getClipX", "()I") { vm, a in let c = try g(vm, a); return .int(Int32(c.clipX - c.tx)) }
        def(gfx, "getClipY", "()I") { vm, a in let c = try g(vm, a); return .int(Int32(c.clipY - c.ty)) }
        def(gfx, "getClipWidth", "()I") { vm, a in .int(Int32(try g(vm, a).clipW)) }
        def(gfx, "getClipHeight", "()I") { vm, a in .int(Int32(try g(vm, a).clipH)) }
        def(gfx, "fillRect", "(IIII)V") { vm, a in
            try g(vm, a).fillRect(x: Int(a.int(1)), y: Int(a.int(2)), w: Int(a.int(3)), h: Int(a.int(4))); return .none
        }
        def(gfx, "drawRect", "(IIII)V") { vm, a in
            try g(vm, a).drawRect(x: Int(a.int(1)), y: Int(a.int(2)), w: Int(a.int(3)), h: Int(a.int(4))); return .none
        }
        def(gfx, "fillRoundRect", "(IIIIII)V") { vm, a in
            try g(vm, a).fillRect(x: Int(a.int(1)), y: Int(a.int(2)), w: Int(a.int(3)), h: Int(a.int(4))); return .none
        }
        def(gfx, "drawRoundRect", "(IIIIII)V") { vm, a in
            try g(vm, a).drawRect(x: Int(a.int(1)), y: Int(a.int(2)), w: Int(a.int(3)), h: Int(a.int(4))); return .none
        }
        def(gfx, "drawLine", "(IIII)V") { vm, a in
            try g(vm, a).drawLine(Int(a.int(1)), Int(a.int(2)), Int(a.int(3)), Int(a.int(4))); return .none
        }
        def(gfx, "drawImage", "(Ljavax/microedition/lcdui/Image;III)V") { vm, a in
            guard let bmp = (a.ref(1) as? Inst)?.native as? Bitmap else { throw vm.newThrowable("java/lang/NullPointerException") }
            try g(vm, a).drawImage(bmp, x: Int(a.int(2)), y: Int(a.int(3)), anchor: Int(a.int(4)))
            return .none
        }
        def(gfx, "drawRegion", "(Ljavax/microedition/lcdui/Image;IIIIIIII)V") { vm, a in
            guard let bmp = (a.ref(1) as? Inst)?.native as? Bitmap else { throw vm.newThrowable("java/lang/NullPointerException") }
            let w = Int(a.int(4)), h = Int(a.int(5))
            let sx = Int(a.int(2)), sy = Int(a.int(3))
            guard sx >= 0, sy >= 0, sx + w <= bmp.width, sy + h <= bmp.height else {
                throw vm.newThrowable("java/lang/IllegalArgumentException", "region outside image")
            }
            try g(vm, a).drawRegion(bmp, sx: sx, sy: sy, w: w, h: h, transform: Int(a.int(6)),
                                    dx: Int(a.int(7)), dy: Int(a.int(8)), anchor: Int(a.int(9)))
            return .none
        }
        def(gfx, "drawRGB", "([IIIIIIIZ)V") { vm, a in
            guard let arr = a.arr(1) else { throw vm.newThrowable("java/lang/NullPointerException") }
            try g(vm, a).drawRGB(arr.i, offset: Int(a.int(2)), scanlength: Int(a.int(3)), x: Int(a.int(4)),
                                 y: Int(a.int(5)), w: Int(a.int(6)), h: Int(a.int(7)), alpha: a.int(8) != 0)
            return .none
        }

        // --- Image ---
        let image = defClass("javax/microedition/lcdui/Image")
        def(image, "createImage", "(II)Ljavax/microedition/lcdui/Image;", isStatic: true) { vm, a in
            let w = Int(a.int(0)), h = Int(a.int(1))
            guard w > 0, h > 0 else { throw vm.newThrowable("java/lang/IllegalArgumentException") }
            let b = Bitmap(width: w, height: h)
            b.fill(0xFFFFFFFF)
            b.mutable = true
            return .ref(vm.imageObject(b))
        }
        def(image, "createImage", "(Ljava/lang/String;)Ljavax/microedition/lcdui/Image;", isStatic: true) { vm, a in
            guard let path = a.str(0)?.string else { throw vm.newThrowable("java/lang/NullPointerException") }
            guard let data = vm.resources.data(for: path), let b = decodePNG(data) else {
                throw vm.newThrowable("java/io/IOException", path)
            }
            return .ref(vm.imageObject(b))
        }
        def(image, "createRGBImage", "([IIIZ)Ljavax/microedition/lcdui/Image;", isStatic: true) { vm, a in
            guard let arr = a.arr(0) else { throw vm.newThrowable("java/lang/NullPointerException") }
            let w = Int(a.int(1)), h = Int(a.int(2)), alpha = a.int(3) != 0
            guard w > 0, h > 0, arr.count >= w * h else { throw vm.newThrowable("java/lang/IllegalArgumentException") }
            let b = Bitmap(width: w, height: h)
            for k in 0..<(w * h) {
                let p = UInt32(bitPattern: arr.i[k])
                b.pixels[k] = alpha ? p : (p | 0xFF000000)
            }
            return .ref(vm.imageObject(b))
        }
        def(image, "getWidth", "()I") { vm, a in
            guard let b = (a.ref(0) as? Inst)?.native as? Bitmap else { throw vm.newThrowable("java/lang/NullPointerException") }
            return .int(Int32(b.width))
        }
        def(image, "getHeight", "()I") { vm, a in
            guard let b = (a.ref(0) as? Inst)?.native as? Bitmap else { throw vm.newThrowable("java/lang/NullPointerException") }
            return .int(Int32(b.height))
        }
        def(image, "getGraphics", "()Ljavax/microedition/lcdui/Graphics;") { vm, a in
            guard let b = (a.ref(0) as? Inst)?.native as? Bitmap else { throw vm.newThrowable("java/lang/NullPointerException") }
            return .ref(vm.graphicsObject(for: GContext(target: b)))
        }

        // --- Media ---
        let control = defClass("javax/microedition/media/Control", sup: nil, isInterface: true)
        let controllable = defClass("javax/microedition/media/Controllable", sup: nil, isInterface: true)
        declare(controllable, "getControl", "(Ljava/lang/String;)Ljavax/microedition/media/Control;")
        let volume = defClass("javax/microedition/media/control/VolumeControl", sup: nil,
                              ifaces: ["javax/microedition/media/Control"], isInterface: true)
        declare(volume, "setLevel", "(I)I")
        let playerIface = defClass("javax/microedition/media/Player", sup: nil,
                                   ifaces: ["javax/microedition/media/Controllable"], isInterface: true)
        for (n, d) in [("close", "()V"), ("deallocate", "()V"), ("getState", "()I"), ("prefetch", "()V"),
                       ("realize", "()V"), ("start", "()V"), ("stop", "()V")] {
            declare(playerIface, n, d)
        }
        _ = control
        let playerImpl = defClass("javax/microedition/media/PlayerImpl",
                                  ifaces: ["javax/microedition/media/Player", "javax/microedition/media/Controllable"])
        let volumeImpl = defClass("javax/microedition/media/control/VolumeControlImpl",
                                  ifaces: ["javax/microedition/media/control/VolumeControl"])
        func pb(_ a: [V]) -> PlayerBox? { (a.ref(0) as? Inst)?.native as? PlayerBox }
        def(playerImpl, "realize", "()V") { _, a in if let p = pb(a), p.state < 200 { p.state = 200 }; return .none }
        def(playerImpl, "prefetch", "()V") { _, a in if let p = pb(a), p.state < 300, p.state > 0 { p.state = 300 }; return .none }
        def(playerImpl, "start", "()V") { vm, a in
            if let p = pb(a), p.state > 0 {
                p.state = 400
                vm.host?.audioStart(p.id)
            }
            return .none
        }
        def(playerImpl, "stop", "()V") { vm, a in
            if let p = pb(a), p.state == 400 { p.state = 300; vm.host?.audioStop(p.id) }
            return .none
        }
        def(playerImpl, "deallocate", "()V") { vm, a in
            if let p = pb(a), p.state > 0 { if p.state == 400 { vm.host?.audioStop(p.id) }; p.state = 200 }
            return .none
        }
        def(playerImpl, "close", "()V") { vm, a in
            if let p = pb(a), p.state != 0 { vm.host?.audioClose(p.id); p.state = 0; vm.players[p.id] = nil }
            return .none
        }
        def(playerImpl, "getState", "()I") { _, a in .int(Int32(pb(a)?.state ?? 0)) }
        def(playerImpl, "getControl", "(Ljava/lang/String;)Ljavax/microedition/media/Control;") { vm, a in
            guard let name = a.str(1)?.string, name.contains("VolumeControl") else { return .null }
            let v = Inst(volumeImpl, fieldCount: 0, defaults: [])
            v.native = (a.ref(0) as? Inst)?.native
            return .ref(v)
        }
        def(volumeImpl, "setLevel", "(I)I") { vm, a in
            let level = max(0, min(100, Int(a.int(1))))
            if let p = (a.ref(0) as? Inst)?.native as? PlayerBox {
                p.level = level
                vm.host?.audioSetVolume(p.id, level: level)
            }
            return .int(Int32(level))
        }
        let manager = defClass("javax/microedition/media/Manager")
        def(manager, "createPlayer", "(Ljava/io/InputStream;Ljava/lang/String;)Ljavax/microedition/media/Player;", isStatic: true) { vm, a in
            guard let stream = (a.ref(0) as? Inst)?.native as? StreamBox else { throw vm.newThrowable("java/lang/NullPointerException") }
            let data = Array(stream.data[stream.pos...])
            stream.pos = stream.data.count
            let box = PlayerBox()
            box.id = vm.host?.audioCreate(data: data) ?? 0
            let p = Inst(playerImpl, fieldCount: 0, defaults: [])
            p.native = box
            vm.players[box.id] = box
            return .ref(p)
        }

        // --- RMS ---
        let rms = defClass("javax/microedition/rms/RecordStore")
        func rb(_ vm: VM, _ a: [V]) throws -> RecordBox {
            guard let r = (a.ref(0) as? Inst)?.native as? RecordBox else { throw vm.newThrowable("java/lang/NullPointerException") }
            return r
        }
        def(rms, "openRecordStore", "(Ljava/lang/String;Z)Ljavax/microedition/rms/RecordStore;", isStatic: true) { vm, a in
            guard let name = a.str(0)?.string else { throw vm.newThrowable("java/lang/NullPointerException") }
            let stored = vm.host?.loadStore(name)
            if stored == nil && a.int(1) == 0 {
                throw vm.newThrowable("javax/microedition/rms/RecordStoreNotFoundException", name)
            }
            let box = vm.recordStores[name] ?? RecordBox(name: name, records: stored ?? [])
            vm.recordStores[name] = box
            if stored == nil { vm.host?.saveStore(name, records: box.records) }
            let s = Inst(rms, fieldCount: 0, defaults: [])
            s.native = box
            return .ref(s)
        }
        def(rms, "closeRecordStore", "()V") { _, _ in .none }
        def(rms, "getNumRecords", "()I") { vm, a in .int(Int32(try rb(vm, a).records.count)) }
        def(rms, "getRecord", "(I)[B") { vm, a in
            let r = try rb(vm, a); let id = Int(a.int(1))
            guard id >= 1, id <= r.records.count else {
                throw vm.newThrowable("javax/microedition/rms/RecordStoreException", "invalid record")
            }
            let bytes = r.records[id - 1]
            let arr = JArr(vm.arrayClass, kind: .byte, count: bytes.count)
            for i in 0..<bytes.count { arr.b[i] = Int8(bitPattern: bytes[i]) }
            return .ref(arr)
        }
        def(rms, "addRecord", "([BII)I") { vm, a in
            let r = try rb(vm, a)
            guard let arr = a.arr(1) else { throw vm.newThrowable("java/lang/NullPointerException") }
            let off = Int(a.int(2)), n = Int(a.int(3))
            guard off >= 0, n >= 0, off + n <= arr.count else { throw vm.newThrowable("java/lang/IllegalArgumentException") }
            r.records.append(arr.b[off..<(off + n)].map { UInt8(bitPattern: $0) })
            vm.host?.saveStore(r.name, records: r.records)
            return .int(Int32(r.records.count))
        }
        def(rms, "setRecord", "(I[BII)V") { vm, a in
            let r = try rb(vm, a); let id = Int(a.int(1))
            guard let arr = a.arr(2) else { throw vm.newThrowable("java/lang/NullPointerException") }
            let off = Int(a.int(3)), n = Int(a.int(4))
            guard id >= 1, id <= r.records.count, off >= 0, n >= 0, off + n <= arr.count else {
                throw vm.newThrowable("javax/microedition/rms/RecordStoreException", "invalid record")
            }
            r.records[id - 1] = arr.b[off..<(off + n)].map { UInt8(bitPattern: $0) }
            vm.host?.saveStore(r.name, records: r.records)
            return .none
        }
    }

    // MARK: Painting

    func paintNow() throws {
        guard needsPaint, let d = currentDisplayable else { return }
        needsPaint = false
        let ctx = GContext(target: screen)
        let g = graphicsObject(for: ctx)
        if let paint = d.cls.lookup(key("paint", "(Ljavax/microedition/lcdui/Graphics;)V")) {
            _ = try invoke(paint, [.ref(d), .ref(g)])
        }
        frameCounter += 1
        onFrame?(screen.pixels, screen.width, screen.height)
    }
}
