import SwiftUI

/// Compact mixer shown from the menu bar.
struct MenuBarView: View {
    @Environment(MixerStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mixer").font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Label(store.defaultOutput?.name ?? "Uscita", systemImage: store.defaultOutput?.symbol(for: .output) ?? "speaker.wave.2")
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    MuteButton(muted: store.masterMuted, level: store.master) { store.setMasterMuted(!store.masterMuted) }
                    LevelSlider(value: store.master, limit: store.masterLimit, muted: store.masterMuted) { store.setMaster($0) }
                    if let output = store.defaultOutput { LockButton(target: .output(output.uid)) }
                }
            }

            if !store.visibleApps.isEmpty {
                Divider()
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(store.visibleApps) { AppStrip(app: $0, length: 120) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }

            Divider()
            HStack {
                Button("Apri Mixer…") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Esci") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .background(MeterVisibility(store: store))
        .frame(width: 320)
    }
}
