import AVFoundation
import SwiftUI

@main
struct CueLagApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var coordinator = CueLagCoordinator()

    init() {
        configureAudioSession()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(settings)
                .environmentObject(coordinator)
                .preferredColorScheme(.dark)
        }
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            print("[CueLag] AudioSession setup failed: \(error.localizedDescription)")
        }
    }
}
