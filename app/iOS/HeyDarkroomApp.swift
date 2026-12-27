import SwiftUI

@main
struct HeyDarkroomApp: App {
    @State private var model = DarkroomModel()
    @Environment(\.scenePhase) private var scene
    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(model)
                .tint(.safelight)
                .preferredColorScheme(.dark)
                .task { await model.start() }
                .onChange(of: scene) { if scene == .active { Task { await model.start() } } }          // you plugged the camera in and came back
        }
    }
}

extension Color {
    /// The one bright colour: it marks what to tap next. Red is only ever used for deleting.
    static let safelight = Color(red: 1.0, green: 0.76, blue: 0.20)
    /// Lesser text. Lighter than the system's grey, so it survives sunlight.
    static let quiet = Color(white: 0.76)
    static let room = Color(red: 0.05, green: 0.045, blue: 0.045)
    static let bench = Color(red: 0.13, green: 0.125, blue: 0.125)
    static let stop = Color(red: 1, green: 0.45, blue: 0.4)
}
