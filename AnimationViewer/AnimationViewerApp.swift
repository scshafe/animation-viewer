import SwiftUI

@main
struct AnimationViewerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(model)
                .task { await model.start() }
        }
    }
}
