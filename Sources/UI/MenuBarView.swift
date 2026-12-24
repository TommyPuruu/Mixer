import SwiftUI

/// Compact mixer shown from the menu bar.
struct MenuBarView: View {
    @Environment(MixerStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 10) {
            MenuMaster()
            MenuApps()
            RoutingProblem()
            Divider()
            HStack {
                Button("Apri Mixer") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Esci") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(width: 280)
        .background(MeterVisibility(store: store))
    }
}

private struct MenuMaster: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            OutputPicker()
                .labelsHidden()
                .buttonStyle(.borderless)
                .fixedSize()
            HStack(spacing: 6) {
                MuteButton(muted: store.masterMuted, level: store.master) { store.setMasterMuted(!store.masterMuted) }
                    .disabled(!store.masterControl.hasMute)
                LevelSlider(value: store.master, limit: store.masterLimit, muted: store.masterMuted) { store.setMaster($0) }
                if let output = store.defaultOutput { LockButton(target: .output(output.uid)) }
            }
        }
    }
}

private struct MenuApps: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        if !store.visibleApps.isEmpty {
            Divider()
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 2) {
                    ForEach(store.visibleApps) { AppStrip(app: $0, compact: true) }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
