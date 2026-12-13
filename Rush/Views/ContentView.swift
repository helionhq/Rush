import SwiftUI

struct ContentView: View {
    @StateObject private var settings = GameSettings()
    @State private var isRacing: Bool = false

    var body: some View {
        ZStack {
            if isRacing {
                RaceView(settings: settings) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isRacing = false
                    }
                }
                .transition(.opacity)
            } else {
                GarageView(settings: settings) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isRacing = true
                    }
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }
}
