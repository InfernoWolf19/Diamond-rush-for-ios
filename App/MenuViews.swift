import SwiftUI
import DiamondRushCore

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            switch model.screen {
            case .menu:
                MenuView()
            case .levels:
                LevelSelectView()
            case .game:
                GameView(session: model.session)
            case .scores:
                ScoresView()
            case .help:
                HelpView()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.screen)
    }
}

struct MenuView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            ArtBackground(name: "background", dim: 0.15)
            VStack(spacing: 16) {
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0..<6, id: \.self) { index in
                        Art.image("diamonds/\(index)")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 34, height: 34)
                    }
                }
                Text("Diamond Rush").titleStyle()
                    .padding(.bottom, 12)
                ArtButton(title: "Play") { model.screen = .levels }
                ArtButton(title: "High Scores") { model.screen = .scores }
                ArtButton(title: "How to Play") { model.screen = .help }
                ArtButton(title: model.soundOn ? "Sound: On" : "Sound: Off") {
                    model.soundOn.toggle()
                }
                Spacer()
                Spacer()
            }
            .padding(.horizontal, 24)
        }
    }
}

struct LevelSelectView: View {
    @EnvironmentObject private var model: AppModel

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 5)

    var body: some View {
        ZStack {
            ArtBackground(name: "gameBackground", dim: 0.3)
            VStack(spacing: 16) {
                HStack {
                    ArtIconButton(name: "game/back") { model.screen = .menu }
                    Spacer()
                    Text("Select Level").titleStyle()
                    Spacer()
                    Color.clear.frame(width: 44, height: 44)
                }
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(1...LevelSpec.maxLevel, id: \.self) { level in
                            LevelCell(level: level, unlocked: model.isUnlocked(level)) {
                                model.startGame(level: level)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }
}

private struct LevelCell: View {
    let level: Int
    let unlocked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(unlocked
                          ? LinearGradient(colors: [Color(red: 0.2, green: 0.85, blue: 0.9),
                                                    Color(red: 0.05, green: 0.5, blue: 0.6)],
                                           startPoint: .top, endPoint: .bottom)
                          : LinearGradient(colors: [Color.gray.opacity(0.6), Color.gray.opacity(0.35)],
                                           startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.yellow.opacity(unlocked ? 0.95 : 0.3), lineWidth: 2)
                if unlocked {
                    Text("\(level)")
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 1, x: 0, y: 1)
                } else {
                    Art.image("levels/lock")
                        .resizable()
                        .scaledToFit()
                        .padding(8)
                }
            }
            .frame(height: 54)
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!unlocked)
    }
}

struct ScoresView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            ArtBackground(name: "gameBackground", dim: 0.3)
            VStack(spacing: 16) {
                HStack {
                    ArtIconButton(name: "game/back") { model.screen = .menu }
                    Spacer()
                    Text("High Scores").titleStyle()
                    Spacer()
                    Color.clear.frame(width: 44, height: 44)
                }
                if model.scores.isEmpty {
                    Spacer()
                    Text("No scores yet.\nScore above \(AppModel.highScoreThreshold) to get on the board.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                } else {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(Array(model.scores.enumerated()), id: \.element.id) { index, entry in
                                HStack {
                                    Text("\(index + 1)")
                                        .frame(width: 28, alignment: .leading)
                                        .foregroundStyle(.yellow)
                                    Text(entry.name)
                                    Spacer()
                                    Text("\(entry.score)").monospacedDigit()
                                }
                                .font(.system(size: 18, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.4)))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }
}

struct HelpView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            ArtBackground(name: "gameBackground", dim: 0.35)
            VStack(spacing: 16) {
                HStack {
                    ArtIconButton(name: "game/back") { model.screen = .menu }
                    Spacer()
                    Text("How to Play").titleStyle()
                    Spacer()
                    Color.clear.frame(width: 44, height: 44)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        helpLine("Tap a diamond that touches at least one other diamond of the same colour. The whole connected group is destroyed.")
                        helpLine("Every diamond is worth 50 points. Diamonds above fall down and new ones drop in from the top.")
                        helpLine("Each level has a target score. Reach it before the timer runs out to clear the level.")
                        helpLine("Finish with time left over and you earn a bonus on the next level.")
                        helpLine("If time runs out you can play the level again, but it costs you \(GameEngine.failPenalty) points.")
                        helpLine("Higher levels bring in more colours, which makes groups harder to find.")
                    }
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.4)))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    private func helpLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 17, weight: .medium, design: .rounded))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
    }
}
