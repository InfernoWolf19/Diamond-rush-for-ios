import SwiftUI
import DiamondRushCore

struct GameView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: GameSession
    @Environment(\.scenePhase) private var scenePhase

    @State private var askName = false
    @State private var playerName = ""

    private let clock = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            ArtBackground(name: "gameBackground", dim: 0.25)

            VStack(spacing: 12) {
                header
                stats
                TimeBar(fraction: session.timeFraction, critical: session.timeCritical)
                    .frame(height: 14)
                BoardView(session: session)
                    .padding(.horizontal, 8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if session.phase == .won {
                winOverlay
            } else if session.phase == .lost {
                loseOverlay
            } else if session.paused {
                pauseOverlay
            }
        }
        .animation(.easeInOut(duration: 0.2), value: session.paused)
        .animation(.easeInOut(duration: 0.2), value: session.phase)
        .onReceive(clock) { _ in
            session.tick(seconds: 0.1)
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase != .active {
                session.pause()
            }
        }
        .onChange(of: session.phase) { newPhase in
            if newPhase == .won {
                model.unlock(session.level + 1)
            }
        }
        .alert("New High Score!", isPresented: $askName) {
            TextField("Name", text: $playerName)
            Button("Save") {
                model.addScore(name: playerName, score: session.score)
                model.goHome()
            }
            Button("Skip", role: .cancel) {
                model.goHome()
            }
        } message: {
            Text("You scored \(session.score).")
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack {
            ArtIconButton(name: "game/home", size: 44) { leave() }
            Spacer()
            VStack(spacing: 0) {
                Text("LEVEL")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.yellow)
                Text("\(session.level)")
                    .font(.system(size: 28, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
            }
            Spacer()
            SymbolButton(systemName: "pause.fill", size: 44) { session.pause() }
        }
    }

    private var stats: some View {
        HStack {
            statBlock(title: "SCORE", value: session.score, alignment: .leading)
            Spacer()
            statBlock(title: "TARGET", value: session.target, alignment: .trailing)
        }
    }

    private func statBlock(title: String, value: Int, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(title)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.yellow)
            Text("\(value)")
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
    }

    private var pauseOverlay: some View {
        OverlayCard {
            Text("Paused").titleStyle()
            ArtButton(title: "Resume", width: 240) { session.resume() }
            ArtButton(title: "Restart Level", width: 240) { session.restartLevel() }
            ArtButton(title: model.soundOn ? "Sound: On" : "Sound: Off", width: 240) {
                model.soundOn.toggle()
            }
            ArtButton(title: "Main Menu", width: 240) { leave() }
        }
    }

    private var winOverlay: some View {
        OverlayCard {
            Text("Congratulation!").titleStyle()
            Text("Completed Level \(session.level)")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text("Score \(session.score)")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(.yellow)
            ArtButton(title: "Next Level", width: 240) { session.startNextLevel() }
            ArtButton(title: "Main Menu", width: 240) { leave() }
        }
    }

    private var loseOverlay: some View {
        OverlayCard {
            Text("Ohh, You lose").titleStyle()
            Text("Target \(session.target)")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text("Score \(session.score)")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(.yellow)
            Text("Playing again costs \(GameEngine.failPenalty) points.")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            ArtButton(title: "Play Again", width: 240) { session.retry() }
            ArtButton(title: "Main Menu", width: 240) { leave() }
        }
    }

    private func leave() {
        if model.qualifiesForHighScore(session.score) {
            playerName = ""
            askName = true
        } else {
            model.goHome()
        }
    }
}

private struct TimeBar: View {
    let fraction: Double
    let critical: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.5))
                Capsule()
                    .fill(critical ? Color.red : Color.yellow)
                    .frame(width: max(0, geo.size.width * CGFloat(fraction)))
                Capsule().stroke(Color.white.opacity(0.6), lineWidth: 1.5)
            }
        }
    }
}

struct BoardView: View {
    @ObservedObject var session: GameSession

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let cell = side / CGFloat(GameEngine.cols)
            ZStack(alignment: .topLeading) {
                ForEach(0..<(GameEngine.rows * GameEngine.cols), id: \.self) { index in
                    let row = index / GameEngine.cols
                    let col = index % GameEngine.cols
                    Art.image((row + col) % 2 == 0 ? "b1" : "b2")
                        .resizable()
                        .frame(width: cell, height: cell)
                        .position(x: (CGFloat(col) + 0.5) * cell, y: (CGFloat(row) + 0.5) * cell)
                }
                ForEach(session.gems) { gem in
                    Art.image("diamonds/\(gem.color)")
                        .resizable()
                        .scaledToFit()
                        .frame(width: cell * 0.9, height: cell * 0.9)
                        .position(x: (CGFloat(gem.col) + 0.5) * cell, y: (CGFloat(gem.row) + 0.5) * cell)
                        .transition(.asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .scale(scale: 0.2).combined(with: .opacity)
                        ))
                }
                ForEach(session.popups) { popup in
                    ScorePopupView(text: "+\(popup.amount)")
                        .position(x: (CGFloat(popup.col) + 0.5) * cell,
                                  y: (CGFloat(popup.row) + 0.5) * cell)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: side, height: side)
            .background(Color.black.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.yellow.opacity(0.8), lineWidth: 2))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let col = Int(value.location.x / cell)
                        let row = Int(value.location.y / cell)
                        guard row >= 0, row < GameEngine.rows, col >= 0, col < GameEngine.cols else { return }
                        session.tap(row: row, col: col)
                    }
            )
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

private struct ScorePopupView: View {
    let text: String
    @State private var lifted = false

    var body: some View {
        Text(text)
            .font(.system(size: 24, weight: .heavy, design: .rounded))
            .foregroundStyle(.yellow)
            .shadow(color: .black, radius: 2, x: 0, y: 1)
            .offset(y: lifted ? -44 : 0)
            .opacity(lifted ? 0 : 1)
            .onAppear {
                withAnimation(.easeOut(duration: 0.85)) {
                    lifted = true
                }
            }
    }
}
