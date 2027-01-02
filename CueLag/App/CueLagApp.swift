import AVFoundation
import SwiftUI

@main
struct CueLagApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var coordinator = CueLagCoordinator()
    @StateObject private var updateChecker = AppUpdateChecker()

    init() {
        configureAudioSession()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(coordinator: coordinator, shell: coordinator.shell)
                .environmentObject(settings)
                .environmentObject(coordinator)
                .environmentObject(updateChecker)
                .onOpenURL { incomingURL in
                    coordinator.handleIncomingSchemeURL(incomingURL, settings: settings)
                }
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
