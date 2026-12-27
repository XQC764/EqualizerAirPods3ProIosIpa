import SwiftUI

@main
struct PulseEQApp: App {
    @StateObject private var audio = AudioEngineManager()
    @StateObject private var soundCloudAccount = SoundCloudAccountManager.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(audio)
                .environmentObject(soundCloudAccount)
                .preferredColorScheme(.dark)
        }
    }
}
