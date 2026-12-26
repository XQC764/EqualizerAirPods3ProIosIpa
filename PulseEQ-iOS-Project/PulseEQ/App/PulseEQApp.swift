import SwiftUI

@main
struct PulseEQApp: App {
    @StateObject private var audio = AudioEngineManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(audio)
                .preferredColorScheme(.dark)
        }
    }
}
