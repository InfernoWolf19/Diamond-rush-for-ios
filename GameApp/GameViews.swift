import SwiftUI
import UIKit

/// Pixel-exact view of the game's 128x128 framebuffer.
struct FrameView: UIViewRepresentable {
    @EnvironmentObject private var runtime: GameRuntime

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.layer.magnificationFilter = .nearest
        view.layer.minificationFilter = .nearest
        view.layer.contentsGravity = .resize
        runtime.frameSink = { [weak view] image in
            view?.layer.contents = image
        }
        runtime.replayLastFrame()
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct GameRootView: View {
    @EnvironmentObject private var runtime: GameRuntime

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                if landscape {
                    landscapeLayout(geo.size)
                } else {
                    portraitLayout(geo.size)
                }
            }
        }
    }

    /// Largest whole-number multiple of the 128px game screen that fits, in device pixels.
    private func screenSide(fitting available: CGFloat) -> CGFloat {
        let scale = UIScreen.main.scale
        let pixels = floor(available * scale)
        let multiple = max(1, floor(pixels / 128))
        return multiple * 128 / scale
    }

    private func portraitLayout(_ size: CGSize) -> some View {
        let side = screenSide(fitting: size.width)
        return VStack(spacing: 0) {
            FrameView()
                .frame(width: side, height: side)
                .padding(.top, 8)
            Spacer(minLength: 0)
            ControlsView()
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
        }
    }

    private func landscapeLayout(_ size: CGSize) -> some View {
        let side = screenSide(fitting: min(size.height, size.width * 0.5))
        return HStack(spacing: 0) {
            DPadView().frame(maxWidth: .infinity)
            FrameView().frame(width: side, height: side)
            ActionButtonsView().frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
    }
}

/// Everything below the screen in portrait.
struct ControlsView: View {
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                SoftKeyButton(title: "LEFT", code: -21)
                Spacer()
                SoftKeyButton(title: "MENU", code: -22)
            }
            HStack(alignment: .center) {
                DPadView()
                Spacer(minLength: 8)
                ActionButtonsView()
            }
        }
    }
}

struct ActionButtonsView: View {
    var body: some View {
        VStack(spacing: 16) {
            HoldButton(code: -20, label: "A", size: 92, filled: true)
            HStack(spacing: 14) {
                HoldButton(code: 42, label: "*", size: 46, filled: false)
                HoldButton(code: 35, label: "#", size: 46, filled: false)
            }
        }
    }
}

struct SoftKeyButton: View {
    let title: String
    let code: Int

    var body: some View {
        HoldButton(code: code, label: title, size: 0, filled: false, wide: true)
    }
}

/// A button that sends key-down on touch and key-up on release (supports holding).
struct HoldButton: View {
    @EnvironmentObject private var runtime: GameRuntime
    let code: Int
    let label: String
    let size: CGFloat
    let filled: Bool
    var wide = false
    @State private var down = false

    var body: some View {
        Text(label)
            .font(.system(size: wide ? 14 : size * 0.32, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: wide ? 96 : size, height: wide ? 38 : size)
            .background(
                Group {
                    if wide {
                        Capsule().fill(down ? Color.orange : Color.white.opacity(0.18))
                    } else {
                        Circle().fill(down ? Color.orange : (filled ? Color.orange.opacity(0.55) : Color.white.opacity(0.18)))
                    }
                }
            )
            .overlay(
                Group {
                    if wide { Capsule().stroke(Color.white.opacity(0.5), lineWidth: 1.5) }
                    else { Circle().stroke(Color.white.opacity(0.5), lineWidth: 1.5) }
                }
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !down {
                            down = true
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            runtime.key(code, pressed: true)
                        }
                    }
                    .onEnded { _ in
                        down = false
                        runtime.key(code, pressed: false)
                    }
            )
    }
}

/// Thumb pad: slide between directions without lifting; diagonals press two keys.
struct DPadView: View {
    @EnvironmentObject private var runtime: GameRuntime
    @State private var active: Set<Int> = []
    private let side: CGFloat = 168

    private let up = -1, down = -6, left = -2, right = -5

    var body: some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.12))
            Circle().stroke(Color.white.opacity(0.4), lineWidth: 1.5)
            arrow("chevron.up", 0, -58, active.contains(up))
            arrow("chevron.down", 0, 58, active.contains(down))
            arrow("chevron.left", -58, 0, active.contains(left))
            arrow("chevron.right", 58, 0, active.contains(right))
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in update(for: value.location) }
                .onEnded { _ in release() }
        )
    }

    private func arrow(_ name: String, _ x: CGFloat, _ y: CGFloat, _ on: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 26, weight: .heavy))
            .foregroundStyle(on ? Color.orange : Color.white.opacity(0.75))
            .offset(x: x, y: y)
    }

    private func update(for point: CGPoint) {
        let dx = point.x - side / 2, dy = point.y - side / 2
        var next: Set<Int> = []
        let dead = side * 0.12
        if hypot(dx, dy) > dead {
            let angle = atan2(dy, dx) // 0 = right, +pi/2 = down
            let deg = angle * 180 / .pi
            // Eight 45-degree sectors around the compass.
            if deg > -67.5 && deg < 67.5 { next.insert(right) }
            if deg > 22.5 && deg < 157.5 { next.insert(down) }
            if deg > 112.5 || deg < -112.5 { next.insert(left) }
            if deg < -22.5 && deg > -157.5 { next.insert(up) }
        }
        for code in active.subtracting(next) { runtime.key(code, pressed: false) }
        for code in next.subtracting(active) { runtime.key(code, pressed: true) }
        active = next
    }

    private func release() {
        for code in active { runtime.key(code, pressed: false) }
        active = []
    }
}
