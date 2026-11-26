import SwiftUI

@main
@MainActor
struct GoodGymApp: App {
    @StateObject private var store: TrainingStore
    @StateObject private var wearable: PhoneWearableLink
    private let isolatedTest: Bool

    init() {
        var testDirectory: URL?
        #if DEBUG && targetEnvironment(simulator)
        if let key = ProcessInfo.processInfo.environment["GOODGYM_UI_TEST_ID"], let id = UUID(uuidString: key) {
            testDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        }
        #endif
        isolatedTest = testDirectory != nil
        let store = TrainingStore(directory: testDirectory)
        _store = StateObject(wrappedValue: store)
        _wearable = StateObject(wrappedValue: PhoneWearableLink(store: store))
    }

    var body: some Scene {
        WindowGroup {
            if isolatedTest {
                TrainingTabs(store: store)
            } else {
                TrainingTabs(store: store)
                    .accountJournalSync(store: store)
                    .onAppear { wearable.start() }
            }
        }
    }
}

private struct CameraRoute: Identifiable {
    let exerciseID: String
    var id: String { exerciseID }
}

private enum TrainingTab: Hashable {
    case today, plans, history, coach
}

@MainActor
private struct TrainingTabs: View {
    @ObservedObject var store: TrainingStore
    @State private var selectedTab = TrainingTab.today
    @State private var camera: CameraRoute?
    @State private var cameraError: String?

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                TodayScreen(store: store) { exercise in
                    camera = CameraRoute(exerciseID: exercise)
                }
            }
            .tabItem { Label("今天", systemImage: "figure.strengthtraining.traditional") }
            .tag(TrainingTab.today)

            NavigationStack {
                PlansScreen(store: store) { selectedTab = .today }
            }
                .tabItem { Label("计划", systemImage: "list.bullet.clipboard") }
                .tag(TrainingTab.plans)

            NavigationStack {
                HistoryScreen(store: store)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            NavigationLink {
                                SyncScreen(store: store)
                            } label: {
                                Label("账户同步", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                    }
            }
                .tabItem { Label("记录", systemImage: "chart.bar.xaxis") }
                .tag(TrainingTab.history)

            NavigationStack {
                CoachScreen(evidence: store.coachEvidence) { proposal in
                    store.applyCoachProposal(proposal)
                }
            }
            .tabItem { Label("教练", systemImage: "bubble.left.and.text.bubble.right") }
            .tag(TrainingTab.coach)
        }
        .tint(Color("AccentColor"))
        .fullScreenCover(item: $camera) { route in
            CameraWorkoutView(exerciseID: route.exerciseID, onObservation: { observation in
                if store.recordCameraSet(exerciseID: route.exerciseID, observation: observation) {
                    camera = nil
                } else {
                    cameraError = store.errorMessage ?? "请重试，训练画面仍保留。"
                    store.errorMessage = nil
                }
            })
            .alert("训练记录未保存", isPresented: Binding(
                get: { cameraError != nil },
                set: { if !$0 { cameraError = nil } }
            )) {
                Button("好") { cameraError = nil }
            } message: { Text(cameraError ?? "") }
        }
        .alert("训练记录", isPresented: Binding(
            get: { camera == nil && store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("好") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }
}
