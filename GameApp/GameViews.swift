import SwiftUI
import UIKit

/// Motorola key codes the game reads.
enum PadKey {
    static let up = -1, down = -6, left = -2, right = -5
    static let fire = -20, softLeft = -21, softRight = -22
    static let star = 42, pound = 35
    /// Not a game key: the on-screen sound-test button.
    static let soundTest = 10_000
}

struct GameRootView: View {
    @EnvironmentObject private var runtime: GameRuntime

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GameContainer()
                .ignoresSafeArea()
        }
    }
}

struct GameContainer: UIViewRepresentable {
    @EnvironmentObject private var runtime: GameRuntime

    func makeUIView(context: Context) -> GameContainerView {
        GameContainerView(runtime: runtime)
    }

    func updateUIView(_ uiView: GameContainerView, context: Context) {}
}

/// Hosts the pixel-exact game screen plus the touch pad, laid out for portrait or landscape.
final class GameContainerView: UIView {
    private let screenView = UIView()
    private let pad = PadView()
    private unowned let runtime: GameRuntime

    init(runtime: GameRuntime) {
        self.runtime = runtime
        super.init(frame: .zero)
        backgroundColor = .black
        isMultipleTouchEnabled = true

        screenView.backgroundColor = .black
        screenView.layer.magnificationFilter = .nearest
        screenView.layer.minificationFilter = .nearest
        screenView.layer.contentsGravity = .resize
        addSubview(screenView)

        pad.onKey = { [weak runtime] code, pressed in runtime?.key(code, pressed: pressed) }
        pad.onCancelAll = { [weak runtime] in runtime?.releaseAllKeys() }
        pad.onSoundTest = { [weak runtime] in runtime?.playTestSound() }
        addSubview(pad)

        runtime.frameSink = { [weak self] image in
            self?.screenView.layer.contents = image
        }
        runtime.replayLastFrame()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Largest whole-number multiple of the 128 px game screen that fits, in device pixels.
    private func screenSide(fitting available: CGFloat) -> CGFloat {
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let multiple = max(1, floor(floor(available * scale) / 128))
        return multiple * 128 / scale
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = safeAreaInsets
        let landscape = bounds.width > bounds.height
        if landscape {
            let side = screenSide(fitting: min(bounds.height - safe.top - safe.bottom, bounds.width * 0.5))
            screenView.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2,
                                      width: side, height: side)
            pad.frame = bounds
        } else {
            let side = screenSide(fitting: min(bounds.width - safe.left - safe.right, bounds.height * 0.55))
            let top = safe.top + 6
            screenView.frame = CGRect(x: (bounds.width - side) / 2, y: top, width: side, height: side)
            pad.frame = CGRect(x: 0, y: screenView.frame.maxY, width: bounds.width,
                               height: bounds.height - screenView.frame.maxY)
        }
        pad.landscape = landscape
        pad.safeInsets = safe
    }

    // MARK: Hardware keyboard (handy in the simulator)

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() }
    }

    private func code(for key: UIKey?) -> Int? {
        switch key?.keyCode {
        case .keyboardUpArrow, .keyboardW: return PadKey.up
        case .keyboardDownArrow, .keyboardS: return PadKey.down
        case .keyboardLeftArrow, .keyboardA: return PadKey.left
        case .keyboardRightArrow, .keyboardD: return PadKey.right
        case .keyboardReturnOrEnter, .keyboardSpacebar, .keyboardZ: return PadKey.fire
        case .keyboardX, .keyboardEscape: return PadKey.softRight
        case .keyboardC: return PadKey.softLeft
        default: return nil
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            if let c = code(for: press.key) { runtime.key(c, pressed: true) } else { unhandled.insert(press) }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            if let c = code(for: press.key) { runtime.key(c, pressed: false) } else { unhandled.insert(press) }
        }
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        runtime.releaseAllKeys()
        super.pressesCancelled(presses, with: event)
    }
}

/// On-screen controls drawn and hit-tested by hand so several fingers work reliably:
/// a strict 4-way D-pad (slide between directions without lifting), A, soft keys, `*` and `#`.
final class PadView: UIView {
    var onKey: ((Int, Bool) -> Void)?
    var onCancelAll: (() -> Void)?
    var onSoundTest: (() -> Void)?
    var landscape = false { didSet { if oldValue != landscape { setNeedsLayout() } } }
    var safeInsets: UIEdgeInsets = .zero { didSet { if oldValue != safeInsets { setNeedsLayout() } } }

    private enum Axis { case horizontal, vertical }
    private var touchKeys: [UITouch: Set<Int>] = [:]
    private var touchAxis: [UITouch: Axis] = [:]
    private var pressed: Set<Int> = []
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    // Geometry (recomputed in layoutSubviews)
    private var dpadCenter = CGPoint.zero
    private var dpadRadius: CGFloat = 80
    private var fireCenter = CGPoint.zero
    private var fireRadius: CGFloat = 46
    private var starCenter = CGPoint.zero
    private var poundCenter = CGPoint.zero
    private var smallRadius: CGFloat = 24
    private var softLeftRect = CGRect.zero
    private var softRightRect = CGRect.zero
    private var testCenter = CGPoint.zero
    private let testRadius: CGFloat = 20

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        let bottom = max(safeInsets.bottom, 12)
        if landscape {
            dpadRadius = min(82, h * 0.26)
            dpadCenter = CGPoint(x: max(safeInsets.left, 16) + dpadRadius + 24, y: h - bottom - dpadRadius - 16)
            fireRadius = min(50, h * 0.16)
            fireCenter = CGPoint(x: w - max(safeInsets.right, 16) - fireRadius - 28, y: h - bottom - fireRadius - 30)
            smallRadius = 24
            starCenter = CGPoint(x: fireCenter.x - fireRadius - smallRadius - 20, y: fireCenter.y - 50)
            poundCenter = CGPoint(x: fireCenter.x - fireRadius - smallRadius - 20, y: fireCenter.y + 20)
            softLeftRect = CGRect(x: max(safeInsets.left, 16) + 8, y: max(safeInsets.top, 8) + 8, width: 96, height: 40)
            softRightRect = CGRect(x: w - max(safeInsets.right, 16) - 104, y: max(safeInsets.top, 8) + 8, width: 96, height: 40)
            testCenter = CGPoint(x: softLeftRect.maxX + 34, y: softLeftRect.midY)
        } else {
            dpadRadius = max(54, min(88, min(w * 0.23, (h - bottom) * 0.27)))
            dpadCenter = CGPoint(x: dpadRadius + 22, y: h - bottom - dpadRadius - 24)
            fireRadius = max(40, min(50, w * 0.12))
            fireCenter = CGPoint(x: w - fireRadius - 26, y: dpadCenter.y + 6)
            smallRadius = 24
            let gapCenterX = (dpadCenter.x + dpadRadius + fireCenter.x - fireRadius) / 2
            starCenter = CGPoint(x: gapCenterX, y: dpadCenter.y - 38)
            poundCenter = CGPoint(x: gapCenterX, y: dpadCenter.y + 38)
            softLeftRect = CGRect(x: 16, y: 12, width: 104, height: 42)
            softRightRect = CGRect(x: w - 120, y: 12, width: 104, height: 42)
            testCenter = CGPoint(x: w / 2, y: softLeftRect.midY)
        }
        setNeedsDisplay()
    }

    // MARK: Hit testing

    private func keys(at p: CGPoint, touch: UITouch) -> Set<Int> {
        let dx = p.x - dpadCenter.x, dy = p.y - dpadCenter.y
        let dist = hypot(dx, dy)
        if dist <= dpadRadius * 1.3 {
            guard dist > dpadRadius * 0.18 else { return [] }
            // Strict 4-way with hysteresis so a thumb near a diagonal doesn't flicker.
            let horizontal: Bool
            switch touchAxis[touch] {
            case .horizontal?: horizontal = abs(dy) <= abs(dx) * 1.35
            case .vertical?: horizontal = abs(dx) > abs(dy) * 1.35
            case nil: horizontal = abs(dx) > abs(dy)
            }
            touchAxis[touch] = horizontal ? .horizontal : .vertical
            if horizontal { return [dx > 0 ? PadKey.right : PadKey.left] }
            return [dy > 0 ? PadKey.down : PadKey.up]
        }
        touchAxis[touch] = nil
        if hypot(p.x - fireCenter.x, p.y - fireCenter.y) <= fireRadius * 1.25 { return [PadKey.fire] }
        if hypot(p.x - starCenter.x, p.y - starCenter.y) <= smallRadius * 1.4 { return [PadKey.star] }
        if hypot(p.x - poundCenter.x, p.y - poundCenter.y) <= smallRadius * 1.4 { return [PadKey.pound] }
        if hypot(p.x - testCenter.x, p.y - testCenter.y) <= testRadius * 1.5 { return [PadKey.soundTest] }
        if softLeftRect.insetBy(dx: -10, dy: -10).contains(p) { return [PadKey.softLeft] }
        if softRightRect.insetBy(dx: -10, dy: -10).contains(p) { return [PadKey.softRight] }
        return []
    }

    private func refresh() {
        var union = Set<Int>()
        for keys in touchKeys.values { union.formUnion(keys) }
        let newlyDown = union.subtracting(pressed)
        let released = pressed.subtracting(union)
        guard !newlyDown.isEmpty || !released.isEmpty else { return }
        if !newlyDown.isEmpty { haptic.impactOccurred() }
        // Release before press so a quick direction change is seen as two distinct inputs.
        for code in released where code != PadKey.soundTest { onKey?(code, false) }
        for code in newlyDown {
            if code == PadKey.soundTest { onSoundTest?() } else { onKey?(code, true) }
        }
        pressed = union
        setNeedsDisplay()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches { touchKeys[t] = keys(at: t.location(in: self), touch: t) }
        refresh()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches { touchKeys[t] = keys(at: t.location(in: self), touch: t) }
        refresh()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches { touchKeys[t] = nil; touchAxis[t] = nil }
        refresh()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches { touchKeys[t] = nil; touchAxis[t] = nil }
        refresh()
        if touchKeys.isEmpty { onCancelAll?() }
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let orange = UIColor(red: 1, green: 0.58, blue: 0.1, alpha: 1)

        // D-pad base
        ctx.setFillColor(UIColor.white.withAlphaComponent(0.10).cgColor)
        ctx.fillEllipse(in: circle(dpadCenter, dpadRadius))
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.4).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: circle(dpadCenter, dpadRadius))
        let arrowOffset = dpadRadius * 0.62
        drawArrow(ctx, at: CGPoint(x: dpadCenter.x, y: dpadCenter.y - arrowOffset), dx: 0, dy: -1,
                  on: pressed.contains(PadKey.up), orange: orange)
        drawArrow(ctx, at: CGPoint(x: dpadCenter.x, y: dpadCenter.y + arrowOffset), dx: 0, dy: 1,
                  on: pressed.contains(PadKey.down), orange: orange)
        drawArrow(ctx, at: CGPoint(x: dpadCenter.x - arrowOffset, y: dpadCenter.y), dx: -1, dy: 0,
                  on: pressed.contains(PadKey.left), orange: orange)
        drawArrow(ctx, at: CGPoint(x: dpadCenter.x + arrowOffset, y: dpadCenter.y), dx: 1, dy: 0,
                  on: pressed.contains(PadKey.right), orange: orange)

        drawButton(ctx, center: fireCenter, radius: fireRadius, label: "A", fontSize: fireRadius * 0.7,
                   on: pressed.contains(PadKey.fire), strong: true, orange: orange)
        drawButton(ctx, center: starCenter, radius: smallRadius, label: "*", fontSize: 24,
                   on: pressed.contains(PadKey.star), strong: false, orange: orange)
        drawButton(ctx, center: poundCenter, radius: smallRadius, label: "#", fontSize: 22,
                   on: pressed.contains(PadKey.pound), strong: false, orange: orange)
        drawButton(ctx, center: testCenter, radius: testRadius, label: "♪", fontSize: 20,
                   on: pressed.contains(PadKey.soundTest), strong: false, orange: orange)
        drawSoft(ctx, rect: softLeftRect, label: "OK", on: pressed.contains(PadKey.softLeft), orange: orange)
        drawSoft(ctx, rect: softRightRect, label: "MENU / SKIP", on: pressed.contains(PadKey.softRight), orange: orange)
    }

    private func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect {
        CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
    }

    private func drawArrow(_ ctx: CGContext, at c: CGPoint, dx: CGFloat, dy: CGFloat, on: Bool, orange: UIColor) {
        let s: CGFloat = 15
        let tip = CGPoint(x: c.x + dx * s, y: c.y + dy * s)
        let a = CGPoint(x: c.x - dx * s * 0.5 + dy * s, y: c.y - dy * s * 0.5 + dx * s)
        let b = CGPoint(x: c.x - dx * s * 0.5 - dy * s, y: c.y - dy * s * 0.5 - dx * s)
        if on {
            ctx.setFillColor(orange.withAlphaComponent(0.35).cgColor)
            ctx.fillEllipse(in: circle(c, dpadRadius * 0.38))
        }
        ctx.setFillColor((on ? orange : UIColor.white.withAlphaComponent(0.8)).cgColor)
        ctx.beginPath()
        ctx.move(to: tip)
        ctx.addLine(to: a)
        ctx.addLine(to: b)
        ctx.closePath()
        ctx.fillPath()
    }

    private func drawButton(_ ctx: CGContext, center: CGPoint, radius: CGFloat, label: String, fontSize: CGFloat,
                            on: Bool, strong: Bool, orange: UIColor) {
        let base = strong ? orange.withAlphaComponent(0.55) : UIColor.white.withAlphaComponent(0.14)
        ctx.setFillColor((on ? orange : base).cgColor)
        ctx.fillEllipse(in: circle(center, radius))
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: circle(center, radius))
        drawText(label, in: circle(center, radius), size: fontSize)
    }

    private func drawSoft(_ ctx: CGContext, rect: CGRect, label: String, on: Bool, orange: UIColor) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2)
        (on ? orange : UIColor.white.withAlphaComponent(0.14)).setFill()
        path.fill()
        UIColor.white.withAlphaComponent(0.55).setStroke()
        path.lineWidth = 1.5
        path.stroke()
        drawText(label, in: rect, size: 14)
    }

    private func drawText(_ text: String, in rect: CGRect, size: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: size, weight: .heavy),
            .foregroundColor: UIColor.white
        ]
        let s = text as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: CGPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2), withAttributes: attrs)
    }
}
