import SwiftUI

@main
struct DiamondRushGameApp: App {
    @StateObject private var runtime = GameRuntime()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            GameRootView()
                .environmentObject(runtime)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .onAppear { runtime.start() }
                .onChange(of: scenePhase) { phase in
                    switch phase {
                    case .active: runtime.resume()
                    default: runtime.pause()
                    }
                }
        }
    }
}
