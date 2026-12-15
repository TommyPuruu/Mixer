import SwiftUI

/// Compact mixer shown from the menu bar.
struct MenuBarView: View {
    @Environment(MixerStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let limit = VolumeMath.limit(boostUnlocked: store.boostUnlocked)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Mixer").font(.headline)
                Spacer()
                BoostLockButton().labelStyle(.iconOnly).controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 4) {
                Label(store.defaultOutput?.name ?? "Uscita", systemImage: store.defaultOutput?.symbol(for: .output) ?? "speaker.wave.2")
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    MuteButton(muted: store.masterMuted, level: store.master) { store.setMasterMuted(!store.masterMuted) }
                    LevelSlider(value: store.master, limit: limit, muted: store.masterMuted) { store.setMaster($0) }
                }
            }

            if !store.visibleApps.isEmpty {
                Divider()
                ForEach(store.visibleApps) { app in
                    let muted = store.isMuted(app.id)
                    HStack(spacing: 8) {
                        AppIcon(pid: app.pid, size: 18).help(app.name)
                        MuteButton(muted: muted, level: store.volume(for: app.id)) { store.setMuted(!muted, for: app.id) }
                        LevelSlider(value: store.volume(for: app.id), limit: limit, muted: muted) { store.setVolume($0, for: app.id) }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(app.name)
                }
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
        .frame(width: 320)
    }
}
