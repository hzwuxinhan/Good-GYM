import SwiftUI

@main
struct GoodGymWatchApp: App {
    @StateObject private var training = WatchTrainingStore()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            WatchWorkoutScreen()
                .environmentObject(training)
                .onAppear { training.activate() }
                .onChange(of: phase) { _, phase in
                    if phase == .active { training.activate() }
                }
        }
    }
}
