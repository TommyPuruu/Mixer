import CoreAudio
import SwiftUI

// MARK: - Shared Audio MIDI Setup sections

/// Sample rate, stream format and buffer size: the "Format" controls of Audio MIDI Setup.
struct FormatSection: View {
    @Environment(MixerStore.self) private var store
    let controls: DeviceControls

    var body: some View {
        let _ = store.formatRevision
        Section("Formato") {
            let rates = controls.availableSampleRates
            if !rates.isEmpty {
                Picker("Frequenza di campionamento", selection: Binding(get: { controls.sampleRate }, set: { new in store.changeFormat { controls.sampleRate = new } })) {
                    ForEach(rates, id: \.self) { Text(Format.sampleRate($0)).tag($0) }
                }
                .disabled(!controls.canSetSampleRate || rates.count < 2)
            }
            let formats = controls.physicalFormats
            if let current = controls.physicalFormat, !formats.isEmpty {
                Picker("Formato", selection: Binding(get: { DeviceControls.describe(current) }, set: { label in
                    store.changeFormat { controls.physicalFormat = formats.first { DeviceControls.describe($0) == label } }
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
                Picker("Buffer di I/O", selection: Binding(get: { controls.bufferFrames }, set: { new in store.changeFormat { controls.bufferFrames = new } })) {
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
                Picker("Sorgente clock", selection: Binding(get: { controls.clockSource }, set: { new in store.changeFormat { controls.clockSource = new } })) {
                    ForEach(clocks, id: \.id) { Text($0.name).tag($0.id) }
                }
            }
        }
    }

    private func latency(_ frames: UInt32) -> String {
        let rate = controls.sampleRate
        guard rate > 0 else { return "" }
        return String(format: "%.1f ms", locale: .current, Double(frames) / rate * 1000)
    }
}

/// Per-channel volume and mute, like the channel list in Audio MIDI Setup.
struct ChannelsSection: View {
    let controls: DeviceControls

    var body: some View {
        let count = controls.channelCount()
        let adjustable = (1...max(count, 1)).filter { controls.hasChannelVolume($0) || controls.hasChannelMute($0) }
        if count > 0, !adjustable.isEmpty {
            Section("Canali") {
                ForEach(adjustable, id: \.self) { channel in
                    ChannelRow(controls: controls, channel: channel, title: title(channel, of: count))
                }
            }
        }
    }

    private func title(_ channel: Int, of count: Int) -> String {
        if let custom = controls.channelName(channel) { return custom }
        if count == 2 { return channel == 1 ? "Sinistro" : "Destro" }
        return "Canale \(channel)"
    }
}

/// Keeps its own copy of the level while it is dragged; the device follows in the background.
private struct ChannelRow: View {
    @Environment(MixerStore.self) private var store
    let controls: DeviceControls
    let channel: Int
    let title: String
    @State private var level: Double = 1
    @State private var muted = false
    @State private var decibels: Float?

    var body: some View {
        HStack(spacing: 12) {
            MuteButton(muted: muted, level: level, microphone: controls.direction == .input) {
                muted.toggle()
                store.write("mute\(channel)", to: controls) { [muted, channel] in $0.setChannelMuted(channel, muted) }
            }
            .disabled(!controls.hasChannelMute(channel))
            Text(title).frame(width: 130, alignment: .leading)
            if controls.hasChannelVolume(channel) {
                SystemSlider(value: level, range: 0...1, label: title, valueLabel: VolumeMath.percent(level)) { new in
                    level = new
                    store.write("volume\(channel)", to: controls) { [channel] in $0.setChannelVolume(channel, Float(new)) }
                }
                Text(decibels.map { String(format: "%.1f dB", locale: .current, $0) } ?? "")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .trailing)
            } else {
                Spacer()
            }
        }
        .onChange(of: store.levelRevision, initial: true) {
            level = Double(controls.channelVolume(channel))
            muted = controls.channelMuted(channel)
            decibels = controls.channelDecibels(channel)
        }
    }
}

/// Internal speakers or headphones, on devices that offer the choice.
private struct SourcePicker: View {
    @Environment(MixerStore.self) private var store
    let controls: DeviceControls

    var body: some View {
        let _ = store.formatRevision
        let sources = controls.dataSources
        if sources.count > 1 {
            Picker("Sorgente", selection: Binding(get: { controls.dataSource }, set: { new in store.changeFormat { controls.dataSource = new } })) {
                ForEach(sources, id: \.id) { Text($0.name).tag($0.id) }
            }
            .disabled(!controls.canSetDataSource)
        }
    }
}

// MARK: - Output

struct OutputDeviceView: View {
    let device: AudioDevice

    var body: some View {
        let controls = DeviceControls(id: device.id, direction: .output)
        Form {
            OutputGeneralSection(device: device, controls: controls)
            EqualizerSection(device: device)
            SpaceSection(device: device)
            FormatSection(controls: controls)
            ChannelsSection(controls: controls)
        }
        .formStyle(.grouped)
        .navigationTitle(device.name)
        .navigationSubtitle(device.transportName)
    }
}

private struct OutputGeneralSection: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice
    let controls: DeviceControls

    var body: some View {
        let isDefault = device.id == store.defaultOutputID
        let isAlert = device.id == store.systemOutputID
        let control = store.control(device, .output)
        let muted = isDefault ? store.masterMuted : control.muted
        Section {
            if isDefault || control.hasVolume {
                HStack(spacing: 12) {
                    MuteButton(muted: muted, level: store.outputLevel(device)) { store.setMuted(!muted, for: device, .output) }
                        .disabled(!control.hasMute)
                    LevelSlider(value: store.outputLevel(device), limit: store.limit(.output(device.uid)), muted: muted) {
                        store.setOutputLevel($0, for: device)
                    }
                    LockButton(target: .output(device.uid))
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Volume")
            }
            Toggle("Usa per l'uscita audio", isOn: Binding(get: { isDefault }, set: { if $0 { store.makeDefault(device, .output) } }))
                .disabled(isDefault)
            Toggle("Usa per avvisi ed effetti sonori", isOn: Binding(get: { isAlert }, set: { if $0 { store.makeDefault(device, .systemOutput) } }))
                .disabled(isAlert)
            SourcePicker(controls: controls)
        }
    }
}

// MARK: - Input

struct InputDeviceView: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice

    var body: some View {
        let controls = DeviceControls(id: device.id, direction: .input)
        let isDefault = device.id == store.defaultInputID
        Form {
            Section {
                InputLevelRow(device: device)
                Toggle("Usa per l'ingresso audio", isOn: Binding(get: { isDefault }, set: { if $0 { store.makeDefault(device, .input) } }))
                    .disabled(isDefault)
                SourcePicker(controls: controls)
            }
            FormatSection(controls: controls)
            ChannelsSection(controls: controls)
        }
        .formStyle(.grouped)
        .navigationTitle(device.name)
        .navigationSubtitle(device.transportName)
    }
}

private struct InputLevelRow: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice

    var body: some View {
        let control = store.control(device, .input)
        HStack(spacing: 12) {
            MuteButton(muted: control.muted, microphone: true) { store.setMuted(!control.muted, for: device, .input) }
                .disabled(!control.hasMute)
            if control.hasVolume {
                LevelSlider(value: control.volume, muted: control.muted) { store.setInputLevel($0, for: device) }
            } else {
                Text("Regolato dal dispositivo").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            MicrophoneLock()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Guadagno")
    }
}
