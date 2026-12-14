import SwiftUI
import Network
import os

@main
struct TeslaMirrorApp: App {
    @State private var localNetworkBrowser: NWBrowser?
    @State private var hasRequestedLocalNetwork = false
    private let logger = Logger(subsystem: "com.local.teslamirror", category: "LocalNetwork")

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear(perform: requestLocalNetworkAccess)
        }
    }

    private func requestLocalNetworkAccess() {
        guard !hasRequestedLocalNetwork else { return }
        hasRequestedLocalNetwork = true
        let browser = NWBrowser(for: .bonjour(type: "_teslamirror._tcp", domain: nil), using: .tcp)
        browser.stateUpdateHandler = { state in
            switch state {
            case .waiting(let error):
                logger.warning("Local Network browser waiting: \(error.localizedDescription, privacy: .public)")
            case .failed(let error):
                logger.error("Local Network browser failed: \(error.localizedDescription, privacy: .public)")
            default:
                break
            }
        }
        localNetworkBrowser = browser
        browser.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            browser.cancel()
            localNetworkBrowser = nil
        }
    }
}
