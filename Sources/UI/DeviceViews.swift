import CoreAudio
import SwiftUI

struct DeviceHeader: View {
    let device: AudioDevice
    let direction: AudioDirection
    let isDefault: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: device.symbol(for: direction))
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(.tint)
                .frame(width: 52, height: 52)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).font(.title3.weight(.semibold))
                Text([device.manufacturer, device.transportName].filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isDefault {
                Text(direction == .output ? "Uscita attuale" : "Ingresso attuale")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.tint.opacity(0.15), in: Capsule())
                    .foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Shared Audio MIDI Setup sections

/// Sample rate, stream format and buffer size: the "Format" controls of Audio MIDI Setup.
struct FormatSection: View {
    @Environment(MixerStore.self) private var store
    let controls: DeviceControls

    var body: some View {
        let _ = store.deviceRevision
        Section("Formato") {
            let rates = controls.availableSampleRates
            if !rates.isEmpty {
                Picker("Frequenza di campionamento", selection: Binding(get: { controls.sampleRate }, set: { controls.sampleRate = $0 })) {
                    ForEach(rates, id: \.self) { Text(Format.sampleRate($0)).tag($0) }
                }
                .disabled(!controls.canSetSampleRate || rates.count < 2)
            }
            let formats = controls.physicalFormats
            if let current = controls.physicalFormat, !formats.isEmpty {
                Picker("Formato", selection: Binding(get: { DeviceControls.describe(current) }, set: { label in
                    controls.physicalFormat = formats.first { DeviceControls.describe($0) == label }
                })) {
                    ForEach(formats.map(DeviceControls.describe), id: \.self) { Text($0).tag($0) }
                    if !formats.map(DeviceControls.describe).contains(DeviceControls.describe(current)) {
                        Text(DeviceControls.describe(current)).tag(DeviceControls.describe(current))
                    }
                }
                .disabled(!controls.canSetPhysicalFormat || formats.count < 2)
            }
            let buffers = controls.bufferFrameOptions
            if !buffers.isEmpty {
                Picker("Buffer di I/O", selection: Binding(get: { controls.bufferFrames }, set: { controls.bufferFrames = $0 })) {
                    ForEach(buffers, id: \.self) { frames in
                        Text("\(frames) campioni · \(latency(frames))").tag(frames)
                    }
                    if !buffers.contains(controls.bufferFrames) {
                        Text("\(controls.bufferFrames) campioni").tag(controls.bufferFrames)
                    }
                }
            }
            let clocks = controls.clockSources
            if clocks.count > 1 {
                Picker("Sorgente clock", selection: Binding(get: { controls.clockSource }, set: { controls.clockSource = $0 })) {
                    ForEach(clocks, id: \.id) { Text($0.name).tag($0.id) }
                }
            }
        }
    }

    private func latency(_ frames: UInt32) -> String {
        let rate = controls.sampleRate
        guard rate > 0 else { return "" }
        return String(format: "%.1f ms", Double(frames) / rate * 1000)
    }
}

/// Per-channel volume and mute, like the channel list in Audio MIDI Setup.
struct ChannelsSection: View {
    @Environment(MixerStore.self) private var store
    let controls: DeviceControls

    var body: some View {
        let _ = store.deviceRevision
        let count = controls.channelCount()
        let adjustable = (1...max(count, 1)).filter { controls.hasChannelVolume($0) || controls.hasChannelMute($0) }
        if count > 0, !adjustable.isEmpty {
            Section("Canali") {
                ForEach(adjustable, id: \.self) { channel in
                    HStack(spacing: 12) {
                        Text(name(channel)).frame(width: 130, alignment: .leading)
                        MuteButton(muted: controls.channelMuted(channel), level: Double(controls.channelVolume(channel)),
                                   microphone: controls.direction == .input) {
                            controls.setChannelMuted(channel, !controls.channelMuted(channel))
                        }
                        .disabled(!controls.hasChannelMute(channel))
                        if controls.hasChannelVolume(channel) {
                            Slider(value: Binding(get: { Double(controls.channelVolume(channel)) },
                                                  set: { controls.setChannelVolume(channel, Float($0)) }), in: 0...1)
                            Text(controls.channelDecibels(channel).map { String(format: "%.1f dB", $0) } ?? "")
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 64, alignment: .trailing)
                        } else {
                            Spacer()
                        }
                    }
                }
            }
        }
    }

    private func name(_ channel: Int) -> String {
        if let custom = controls.channelName(channel) { return custom }
        if controls.channelCount() == 2 { return channel == 1 ? "1 · Sinistro" : "2 · Destro" }
        return "Canale \(channel)"
    }
}

// MARK: - Output

struct OutputDeviceView: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice

    var body: some View {
        let _ = store.deviceRevision
        let controls = DeviceControls(id: device.id, direction: .output)
        let isDefault = device.id == store.defaultOutputID
        let fx = store.effects(for: device)
        Form {
            Section { DeviceHeader(device: device, direction: .output, isDefault: isDefault) }

            Section("Generale") {
                Toggle("Usa per l'uscita audio", isOn: Binding(get: { isDefault }, set: { if $0 { store.makeDefault(device, .output) } }))
                    .disabled(isDefault)
                Toggle("Usa per avvisi ed effetti sonori", isOn: Binding(get: { device.id == store.systemOutputID },
                                                                        set: { if $0 { store.makeDefault(device, .systemOutput) } }))
                    .disabled(device.id == store.systemOutputID)
                if isDefault || controls.hasVolume {
                    LabeledContent("Volume") {
                        HStack(spacing: 8) {
                            LevelSlider(value: store.outputLevel(device), limit: store.limit(.output(device.uid)),
                                        muted: isDefault ? store.masterMuted : controls.hasMute && controls.isMuted) {
                                store.setOutputLevel($0, for: device)
                            }
                            LockButton(target: .output(device.uid))
                        }
                    }
                }
                if controls.hasMute {
                    Toggle("Disattiva audio", isOn: Binding(get: { controls.isMuted }, set: { muted in
                        if isDefault { store.setMasterMuted(muted) } else { controls.isMuted = muted }
                    }))
                }
                let sources = controls.dataSources
                if sources.count > 1 {
                    Picker("Sorgente", selection: Binding(get: { controls.dataSource }, set: { controls.dataSource = $0 })) {
                        ForEach(sources, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .disabled(!controls.canSetDataSource)
                }
            }

            FormatSection(controls: controls)
            ChannelsSection(controls: controls)
            EqualizerSection(device: device, effects: fx)
            ToneSection(device: device, effects: fx)
            SpaceSection(device: device, effects: fx)

            Section {
                Toggle(isOn: binding(fx, \.limiter)) {
                    Text("Limitatore")
                    Text("Impedisce la distorsione quando il volume supera il 100 % o l'equalizzatore aumenta il livello.")
                }
            } header: {
                Text("Protezione")
            } footer: {
                HStack {
                    Text(isDefault ? "Gli effetti sono applicati in tempo reale." : "Gli effetti si applicano quando questo dispositivo è l'uscita audio.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Ripristina effetti") { store.updateEffects(for: device) { $0 = DeviceEffects() } }
                        .disabled(fx == DeviceEffects())
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(device.name)
    }

    private func binding<V>(_ fx: DeviceEffects, _ key: WritableKeyPath<DeviceEffects, V>) -> Binding<V> {
        Binding(get: { fx[keyPath: key] }, set: { value in store.updateEffects(for: device) { $0[keyPath: key] = value } })
    }
}

// MARK: - Input

struct InputDeviceView: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice

    var body: some View {
        let _ = store.deviceRevision
        let controls = DeviceControls(id: device.id, direction: .input)
        let isDefault = device.id == store.defaultInputID
        Form {
            Section { DeviceHeader(device: device, direction: .input, isDefault: isDefault) }
            Section("Generale") {
                Toggle("Usa per l'ingresso audio", isOn: Binding(get: { isDefault }, set: { if $0 { store.makeDefault(device, .input) } }))
                    .disabled(isDefault)
                if controls.hasVolume {
                    LabeledContent("Guadagno") {
                        HStack(spacing: 8) {
                            LevelSlider(value: Double(controls.volume), muted: controls.hasMute && controls.isMuted) { controls.volume = Float($0) }
                            MicrophoneLock()
                        }
                    }
                } else {
                    LabeledContent("Guadagno") {
                        HStack(spacing: 8) {
                            Text("Fisso (gestito dal dispositivo)")
                            MicrophoneLock()
                        }
                    }
                }
                if controls.hasMute {
                    Toggle("Disattiva microfono", isOn: Binding(get: { controls.isMuted }, set: { controls.isMuted = $0 }))
                }
                let sources = controls.dataSources
                if sources.count > 1 {
                    Picker("Sorgente", selection: Binding(get: { controls.dataSource }, set: { controls.dataSource = $0 })) {
                        ForEach(sources, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .disabled(!controls.canSetDataSource)
                }
            }
            FormatSection(controls: controls)
            ChannelsSection(controls: controls)
        }
        .formStyle(.grouped)
        .navigationTitle(device.name)
    }
}
