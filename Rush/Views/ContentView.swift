import SwiftUI

struct ContentView: View {
    @StateObject private var settings = GameSettings()
    @State private var isRacing: Bool = false

    var body: some View {
        ZStack {
            if isRacing {
                RaceView(settings: settings) {
                    isRacing = false
                }
            } else {
                GarageView(settings: settings) {
                    isRacing = true
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task {
            // Preload 3D OBJ/MTL templates off the main thread at launch so Garage & Drive never hitch!
            await Task.detached(priority: .userInitiated) {
                ModelLoader.shared.preloadAllTemplates()
            }.value
        }
    }
}
