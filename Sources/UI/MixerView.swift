import SwiftUI

struct MixerView: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        Form {
            masterSection
            appsSection
            microphonesSection
        }
        .formStyle(.grouped)
        .navigationTitle("Mixer")
        .navigationSubtitle(store.defaultOutput?.name ?? "")
    }

    private var limit: Double { VolumeMath.limit(boostUnlocked: store.boostUnlocked) }

    // MARK: Master

    private var masterSection: some View {
        Section {
            HStack(spacing: 12) {
                MuteButton(muted: store.masterMuted, level: store.master) { store.setMasterMuted(!store.masterMuted) }
                    .disabled(!(store.outputControls?.hasMute ?? false))
                VStack(alignment: .leading, spacing: 6) {
                    LevelSlider(value: store.master, limit: limit, muted: store.masterMuted) { store.setMaster($0) }
                    if store.isRouting { LevelMeter { store.outputPeak }.padding(.trailing, 58) }
                }
                .frame(maxWidth: .infinity)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Volume generale")

            if let output = store.defaultOutput {
                Picker(selection: Binding(get: { output.id }, set: { id in
                    if let device = store.outputDevices.first(where: { $0.id == id }) { store.makeDefault(device, .output) }
                })) {
                    ForEach(store.outputDevices) { device in
                        Label(device.name, systemImage: device.symbol(for: .output)).tag(device.id)
                    }
                } label: {
                    Text("Uscita")
                }
            }
        } header: {
            Text("Volume generale")
        } footer: {
            RoutingStatus()
        }
    }

    // MARK: Applications

    private var appsSection: some View {
        Section("Applicazioni") {
            if store.visibleApps.isEmpty {
                HStack {
                    Spacer()
                    VStack(spacing: 6) {
                        Image(systemName: "music.note.list").font(.title2).foregroundStyle(.tertiary)
                        Text("Nessuna app sta riproducendo audio").foregroundStyle(.secondary)
                        Text("Le app compaiono qui appena emettono suoni.").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 14)
                    Spacer()
                }
            } else {
                ForEach(store.visibleApps) { app in
                    AppRow(app: app, limit: limit)
                }
            }
        }
    }

    // MARK: Microphones

    private var microphonesSection: some View {
        Section {
            ForEach(store.inputDevices) { device in
                MicrophoneRow(device: device, isDefault: device.id == store.defaultInputID)
            }
        } header: {
            Text("Microfoni")
        } footer: {
            Text("Il guadagno dei microfoni è quello dell'hardware, regolabile fino al 100 %.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AppRow: View {
    @Environment(MixerStore.self) private var store
    let app: AudioApp
    let limit: Double

    var body: some View {
        let muted = store.isMuted(app.id)
        let volume = store.volume(for: app.id)
        HStack(spacing: 12) {
            AppIcon(pid: app.pid, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).lineLimit(1)
                if store.isRouting, abs(store.effectiveGain(for: app.id) - 1) > 0.001 {
                    LevelMeter { store.peak(app: app.id) }
                } else {
                    Text(app.isPlaying ? "In riproduzione" : "In pausa")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 150, alignment: .leading)
            MuteButton(muted: muted, level: volume) { store.setMuted(!muted, for: app.id) }
            LevelSlider(value: volume, limit: limit, muted: muted) { store.setVolume($0, for: app.id) }
        }
        .contextMenu {
            Button("Ripristina 100 %") { store.resetApp(app.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.name)
    }
}

struct MicrophoneRow: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice
    let isDefault: Bool

    var body: some View {
        let _ = store.deviceRevision
        let controls = DeviceControls(id: device.id, direction: .input)
        HStack(spacing: 12) {
            Image(systemName: device.symbol(for: .input))
                .frame(width: 24)
                .foregroundStyle(isDefault ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(1)
                Text(isDefault ? "Ingresso attuale" : device.transportName).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 150, alignment: .leading)
            MuteButton(muted: controls.hasMute && controls.isMuted, microphone: true) { controls.isMuted.toggle() }
                .disabled(!controls.hasMute)
            if controls.hasVolume {
                LevelSlider(value: Double(controls.volume), muted: controls.hasMute && controls.isMuted) { controls.volume = Float($0) }
            } else {
                Text("Volume fisso").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

struct RoutingStatus: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        switch store.routingState {
        case .running:
            Label("Mixer sta elaborando l'audio di questa uscita.", systemImage: "waveform")
                .font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                HStack {
                    Button("Apri Impostazioni Privacy") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                    }
                    Button("Riprova") { store.restartRouting() }
                }
                .controlSize(.small)
            }
        case .needsPermission:
            VStack(alignment: .leading, spacing: 6) {
                Label("Per regolare il volume delle app, superare il 100 % e usare l'equalizzatore, consenti a Mixer la registrazione dell'audio di sistema. Fino ad allora l'audio resta invariato.",
                      systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.orange)
                HStack {
                    Button("Apri Impostazioni Privacy") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                    }
                    Button("Riprova") { store.restartRouting() }
                }
                .controlSize(.small)
            }
        case .idle:
            Label("Nessuna elaborazione: l'audio va direttamente all'uscita.", systemImage: "bolt.horizontal.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
