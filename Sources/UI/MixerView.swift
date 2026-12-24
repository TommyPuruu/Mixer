import SwiftUI

/// Each section reads only what it shows, so moving one control redraws that section alone.
struct MixerView: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        Form {
            MasterSection()
            AppsSection()
            MicrophonesSection()
        }
        .formStyle(.grouped)
        .background(MeterVisibility(store: store))
        .navigationTitle("Mixer")
    }
}

private struct MasterSection: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        Section {
            OutputPicker()
            HStack(spacing: 12) {
                MuteButton(muted: store.masterMuted, level: store.master) { store.setMasterMuted(!store.masterMuted) }
                    .disabled(!store.masterControl.hasMute)
                LevelSlider(value: store.master, limit: store.masterLimit, muted: store.masterMuted) { store.setMaster($0) }
                if let output = store.defaultOutput { LockButton(target: .output(output.uid)) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Volume generale")
            HStack(spacing: 12) {
                Text("Livello")
                LevelMeter { store.outputPeak }
            }
        } header: {
            Text("Volume generale")
        } footer: {
            RoutingProblem()
        }
    }
}

struct OutputPicker: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        Picker("Uscita", selection: Binding(get: { store.defaultOutputID }, set: { id in
            if let device = store.outputDevices.first(where: { $0.id == id }) { store.makeDefault(device, .output) }
        })) {
            ForEach(store.outputDevices) { device in
                Label(device.name, systemImage: device.symbol(for: .output)).tag(device.id)
            }
        }
    }
}

private struct AppsSection: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        Section("App") {
            if store.visibleApps.isEmpty {
                Text("Le app compaiono qui quando riproducono audio.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(store.visibleApps) { AppStrip(app: $0) }
                    }
                    .padding(.vertical, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}

private struct MicrophonesSection: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        if !store.inputDevices.isEmpty {
            Section("Microfoni") {
                ForEach(store.inputDevices) { device in
                    MicrophoneRow(device: device, isDefault: device.id == store.defaultInputID)
                }
            }
        }
    }
}

struct MicrophoneRow: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice
    let isDefault: Bool

    var body: some View {
        let control = store.control(device, .input)
        HStack(spacing: 12) {
            MuteButton(muted: control.muted, microphone: true) { store.setMuted(!control.muted, for: device, .input) }
                .disabled(!control.hasMute)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(1)
                if isDefault { Text("Ingresso attuale").font(.caption).foregroundStyle(.secondary) }
            }
            .frame(width: 170, alignment: .leading)
            if control.hasVolume {
                LevelSlider(value: control.volume, muted: control.muted) { store.setInputLevel($0, for: device) }
            } else {
                Text("Regolato dal dispositivo").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            MicrophoneLock()
        }
    }
}

/// Shown only when something needs the user; normal operation adds nothing to the page.
struct RoutingProblem: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        switch store.routingState {
        case .failed(let message):
            notice(message, "exclamationmark.triangle.fill")
        case .needsPermission:
            permissionNotice
        case .idle where store.metersNeedPermission:
            permissionNotice
        case .idle, .running:
            EmptyView()
        }
    }

    private var permissionNotice: some View {
        notice("Consenti a Mixer la registrazione dell'audio di sistema per regolare le app, vederne i livelli, superare il 100 % e usare l'equalizzatore. Fino ad allora l'audio resta invariato.",
               "exclamationmark.triangle.fill")
    }

    private func notice(_ text: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(text, systemImage: symbol)
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Apri Impostazioni") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                }
                Button("Riprova") { store.restartRouting() }
            }
            .controlSize(.small)
        }
    }
}
