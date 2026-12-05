import SwiftUI

@main
struct TrackpadApp: App {
    @StateObject private var model = SessionModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}
