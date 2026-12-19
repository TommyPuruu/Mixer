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
        .background(MeterVisibility(store: store))
        .navigationTitle("Mixer")
        .navigationSubtitle(store.defaultOutput?.name ?? "")
    }

    // MARK: Master

    private var masterSection: some View {
        Section {
            HStack(spacing: 12) {
                MuteButton(muted: store.masterMuted, level: store.master) { store.setMasterMuted(!store.masterMuted) }
                    .disabled(!(store.outputControls?.hasMute ?? false))
                VStack(alignment: .leading, spacing: 6) {
                    LevelSlider(value: store.master, limit: store.masterLimit, muted: store.masterMuted) { store.setMaster($0) }
                    if store.isRouting { LevelMeter { store.outputPeak }.padding(.trailing, 58) }
                }
                .frame(maxWidth: .infinity)
                if let output = store.defaultOutput { LockButton(target: .output(output.uid)) }
            }
            .accessibilityElement(children: .contain)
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
            MicrophoneLock()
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
            permissionNotice
        case .idle where store.metersNeedPermission:
            permissionNotice
        case .idle:
            Label("Nessuna elaborazione: l'audio va direttamente all'uscita.", systemImage: "bolt.horizontal.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var permissionNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Per mostrare i livelli delle app, regolarne il volume, superare il 100 % e usare l'equalizzatore, consenti a Mixer la registrazione dell'audio di sistema. Fino ad allora l'audio resta invariato.",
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
    }
}
