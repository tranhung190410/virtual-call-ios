import SwiftUI

@main
struct VirtualCallApp: App {
    @StateObject private var callManager = CallManager()

    var body: some Scene {
        WindowGroup {
            PasscodeGateView()
                .environmentObject(callManager)
        }
    }
}
