import Foundation

/// Public surface used by the iOS app and the headless test runner.
extension VM {
    /// Instantiates and starts the MIDlet class (runs its constructor, then `startApp`).
    public func startMIDlet(className: String) throws {
        try withLock {
            let c = try findClass(className)
            try ensureInitialized(c)
            let obj = instantiate(c)
            midlet = obj as? Inst
            guard let ctor = c.lookup(key("<init>", "()V")) else {
                throw VMError(description: "MIDlet has no default constructor")
            }
            _ = try invoke(ctor, [.ref(obj)])
            if let start = c.lookup(key("startApp", "()V")) {
                _ = try invoke(start, [.ref(obj)])
            }
        }
    }

    /// MIDlet lifecycle: the app went to the background.
    public func pauseMIDlet() {
        withLock {
            guard let m = midlet, let pause = m.cls.lookup(key("pauseApp", "()V")) else { return }
            do { _ = try invoke(pause, [.ref(m)]) } catch { report(error) }
        }
    }

    /// MIDlet lifecycle: the app is active again.
    public func resumeMIDlet() {
        withLock {
            guard let m = midlet, let start = m.cls.lookup(key("startApp", "()V")) else { return }
            do { _ = try invoke(start, [.ref(m)]) } catch { report(error) }
        }
    }

    /// Delivers a key event (J2ME key codes) to the current canvas.
    public func sendKey(_ code: Int, pressed: Bool) {
        withLock {
            guard let d = currentDisplayable else { return }
            let name = pressed ? "keyPressed" : "keyReleased"
            do {
                if let m = hasOverride(d, name: name, desc: "(I)V") {
                    _ = try invoke(m, [.ref(d), .int(Int32(code))])
                }
            } catch {
                report(error)
            }
        }
    }

    public func sendKeyRepeat(_ code: Int) {
        withLock {
            guard let d = currentDisplayable else { return }
            do {
                if let m = hasOverride(d, name: "keyRepeated", desc: "(I)V") {
                    _ = try invoke(m, [.ref(d), .int(Int32(code))])
                }
            } catch {
                report(error)
            }
        }
    }

    /// Paints if the game asked for a repaint since the last frame.
    @discardableResult
    public func paintIfNeeded() -> Bool {
        withLock {
            guard needsPaint else { return false }
            do { try paintNow() } catch { report(error) }
            return true
        }
    }

    /// Gives read access to the latest frame (ARGB, row-major).
    public func withFrame<T>(_ body: (UnsafeBufferPointer<UInt32>, Int, Int) -> T) -> T {
        withLock {
            screen.pixels.withUnsafeBufferPointer { body($0, screen.width, screen.height) }
        }
    }

    /// Called by the host when a MIDI player reached its end.
    public func audioDidFinish(_ id: Int) {
        withLock {
            if let p = players[id], p.state == 400 { p.state = 300 }
        }
    }

    func report(_ error: Error) {
        if let t = error as? JavaThrow {
            host?.log("[uncaught] \(t.obj.cls.name): " + (((t.obj.native as? ThrowInfo)?.message) ?? ""))
        } else {
            host?.log("[vm error] \(error)")
        }
    }

    func spawn(_ threadObject: Inst) {
        let t = Thread { [unowned self] in
            self.lockAcquire()
            self.depth = 0
            do {
                _ = try self.invokeVirtual(threadObject, name: "run", desc: "()V")
            } catch {
                self.report(error)
            }
            self.lockRelease()
        }
        t.stackSize = 16 * 1024 * 1024
        t.start()
    }
}
