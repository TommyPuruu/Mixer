import SwiftUI

@main
struct MixerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var store: MixerStore

    init() {
        // Unit tests host the app: skip Core Audio monitoring there.
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let store = MixerStore(startMonitoring: !testing)
        _store = State(initialValue: store)
        AppDelegate.store = store
    }

    var body: some Scene {
        Window("Mixer", id: "main") {
            RootView()
                .environment(store)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 900, height: 640)
        .windowToolbarStyle(.unified)

        MenuBarExtra {
            MenuBarView()
                .environment(store)
        } label: {
            Image(systemName: store.isRouting ? "slider.horizontal.3" : "slider.horizontal.3")
                .accessibilityLabel("Mixer")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var store: MixerStore?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Self.store?.shutdown() }   // hand every app back to macOS immediately
    }
}
