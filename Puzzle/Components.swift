import SwiftUI

/// Full-screen artwork, cropped to fill, optionally dimmed for readability.
struct ArtBackground: View {
    let name: String
    var dim: Double = 0

    var body: some View {
        GeometryReader { geo in
            Art.image(name)
                .resizable()
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .overlay(Color.black.opacity(dim))
        }
        .ignoresSafeArea()
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Orange bar button using the original menu bar artwork.
struct ArtButton: View {
    let title: String
    var width: CGFloat = 260
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Art.image("menubar")
                    .resizable()
                    .frame(width: width, height: 46)
                Text(title)
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 1, x: 0, y: 1)
            }
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// Round button using one of the original 40x40 icons.
struct ArtIconButton: View {
    let name: String
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Art.image(name)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// Round button with an SF Symbol, styled to sit next to the art buttons.
struct SymbolButton: View {
    let systemName: String
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.orange.gradient))
                .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 2))
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// Dimmed backdrop with a centred card, used for pause / win / lose.
struct OverlayCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 14) {
                content
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(
                RoundedRectangle(cornerRadius: 22)
                    .fill(Color(red: 0.25, green: 0.12, blue: 0.05).opacity(0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22)
                    .stroke(Color.orange.opacity(0.9), lineWidth: 2)
            )
            .padding(24)
        }
        .transition(.opacity)
    }
}

extension View {
    func titleStyle() -> some View {
        self
            .font(.system(size: 30, weight: .black, design: .rounded))
            .foregroundStyle(
                LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom)
            )
            .shadow(color: .black.opacity(0.7), radius: 2, x: 0, y: 2)
    }
}
