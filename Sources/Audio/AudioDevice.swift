import AudioToolbox
import CoreAudio
import Foundation

enum AudioDirection: Sendable {
    case output, input
    var scope: AudioObjectPropertyScope { self == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput }
}

/// A hardware (or virtual) audio device as reported by Core Audio.
struct AudioDevice: Identifiable, Hashable, Sendable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let manufacturer: String
    let transport: UInt32
    let outputChannels: Int
    let inputChannels: Int

    var hasOutput: Bool { outputChannels > 0 }
    var hasInput: Bool { inputChannels > 0 }

    var transportName: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "Integrato"
        case kAudioDeviceTransportTypeUSB: "USB"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "Bluetooth"
        case kAudioDeviceTransportTypeHDMI: "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: "DisplayPort"
        case kAudioDeviceTransportTypeAirPlay: "AirPlay"
        case kAudioDeviceTransportTypeThunderbolt: "Thunderbolt"
        case kAudioDeviceTransportTypeAggregate: "Aggregato"
        case kAudioDeviceTransportTypeVirtual: "Virtuale"
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: "Continuity"
        default: "Altro"
        }
    }

    /// SF Symbol that best describes the device.
    func symbol(for direction: AudioDirection) -> String {
        let lower = name.lowercased()
        if direction == .input {
            if transport == kAudioDeviceTransportTypeContinuityCaptureWired || transport == kAudioDeviceTransportTypeContinuityCaptureWireless { return "iphone" }
            if lower.contains("airpods") { return "airpods" }
            if lower.contains("earpods") { return "earpods" }
            return "mic"
        }
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("earpods") { return "earpods" }
        if lower.contains("homepod") { return "homepod" }
        if lower.contains("beats") || lower.contains("headphone") || lower.contains("cuffie") || lower.contains("headset") { return "headphones" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeAirPlay: return "airplay.audio"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "hifispeaker"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "rectangle.stack"
        default: return "hifispeaker.2"
        }
    }

    /// Prefix of the private aggregate devices created by the routing engine (hidden from the UI).
    static let privateUIDPrefix = "app.mixer.route."

    static func all() -> [AudioDevice] {
        CA.array(CA.system, CA.address(kAudioHardwarePropertyDevices), as: AudioObjectID.self)
            .compactMap(AudioDevice.init(id:))
            .filter { !$0.uid.hasPrefix(privateUIDPrefix) }
    }

    init?(id: AudioObjectID) {
        guard let uid = CA.string(id, CA.address(kAudioDevicePropertyDeviceUID)) else { return nil }
        self.id = id
        self.uid = uid
        name = CA.string(id, CA.address(kAudioObjectPropertyName)) ?? "Dispositivo"
        manufacturer = CA.string(id, CA.address(kAudioObjectPropertyManufacturer)) ?? ""
        transport = CA.get(id, CA.address(kAudioDevicePropertyTransportType), as: UInt32.self) ?? 0
        outputChannels = Self.channelCount(id, .output)
        inputChannels = Self.channelCount(id, .input)
    }

    static func channelCount(_ id: AudioObjectID, _ direction: AudioDirection) -> Int {
        var address = CA.address(kAudioDevicePropertyStreamConfiguration, direction.scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

// MARK: - Defaults

enum DefaultDevice {
    case output, input, systemOutput
    var selector: AudioObjectPropertySelector {
        switch self {
        case .output: kAudioHardwarePropertyDefaultOutputDevice
        case .input: kAudioHardwarePropertyDefaultInputDevice
        case .systemOutput: kAudioHardwarePropertyDefaultSystemOutputDevice
        }
    }
    var id: AudioObjectID { CA.get(CA.system, CA.address(selector), as: AudioObjectID.self) ?? 0 }
    func set(_ device: AudioObjectID) { CA.set(CA.system, CA.address(selector), device) }
}

// MARK: - Controls (the same settings Audio MIDI Setup exposes)

struct DeviceControls: Equatable, Sendable {
    let id: AudioObjectID
    let direction: AudioDirection
    var scope: AudioObjectPropertyScope { direction.scope }

    // Main volume (virtual main control, works on devices that only have per-channel volume too)
    private var mainVolume: AudioObjectPropertyAddress { CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope) }
    var hasVolume: Bool { CA.isSettable(id, mainVolume) }
    var volume: Float {
        get { CA.get(id, mainVolume, as: Float32.self) ?? 1 }
        nonmutating set { CA.set(id, mainVolume, Float32(min(max(newValue, 0), 1))) }
    }

    private var muteAddress: AudioObjectPropertyAddress { CA.address(kAudioDevicePropertyMute, scope) }
    var hasMute: Bool { CA.isSettable(id, muteAddress) }
    var isMuted: Bool {
        get { (CA.get(id, muteAddress, as: UInt32.self) ?? 0) != 0 }
        nonmutating set { CA.set(id, muteAddress, UInt32(newValue ? 1 : 0)) }
    }

    private var balanceAddress: AudioObjectPropertyAddress { CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainBalance, scope) }
    var hasBalance: Bool { CA.isSettable(id, balanceAddress) }

    // Per-channel volume (element 1…n), as in Audio MIDI Setup
    func channelCount() -> Int { AudioDevice.channelCount(id, direction) }
    func hasChannelVolume(_ channel: Int) -> Bool { CA.isSettable(id, CA.address(kAudioDevicePropertyVolumeScalar, scope, UInt32(channel))) }
    func channelVolume(_ channel: Int) -> Float { CA.get(id, CA.address(kAudioDevicePropertyVolumeScalar, scope, UInt32(channel)), as: Float32.self) ?? 1 }
    func setChannelVolume(_ channel: Int, _ value: Float) { CA.set(id, CA.address(kAudioDevicePropertyVolumeScalar, scope, UInt32(channel)), Float32(min(max(value, 0), 1))) }
    func channelDecibels(_ channel: Int) -> Float? { CA.get(id, CA.address(kAudioDevicePropertyVolumeDecibels, scope, UInt32(channel)), as: Float32.self) }
    func hasChannelMute(_ channel: Int) -> Bool { CA.isSettable(id, CA.address(kAudioDevicePropertyMute, scope, UInt32(channel))) }
    func channelMuted(_ channel: Int) -> Bool { (CA.get(id, CA.address(kAudioDevicePropertyMute, scope, UInt32(channel)), as: UInt32.self) ?? 0) != 0 }
    func setChannelMuted(_ channel: Int, _ muted: Bool) { CA.set(id, CA.address(kAudioDevicePropertyMute, scope, UInt32(channel)), UInt32(muted ? 1 : 0)) }
    func channelName(_ channel: Int) -> String? {
        CA.string(id, CA.address(kAudioObjectPropertyElementName, scope, UInt32(channel))).flatMap { $0.isEmpty ? nil : $0 }
    }

    // Sample rate
    var sampleRate: Double {
        get { CA.get(id, CA.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self) ?? 0 }
        nonmutating set { CA.set(id, CA.address(kAudioDevicePropertyNominalSampleRate), Float64(newValue)) }
    }
    var canSetSampleRate: Bool { CA.isSettable(id, CA.address(kAudioDevicePropertyNominalSampleRate)) }
    var availableSampleRates: [Double] {
        let standard: [Double] = [8000, 11025, 16000, 22050, 32000, 44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000]
        let ranges = CA.array(id, CA.address(kAudioDevicePropertyAvailableNominalSampleRates), as: AudioValueRange.self)
        var rates = Set<Double>()
        for range in ranges {
            if range.mMinimum == range.mMaximum { rates.insert(range.mMinimum) }
            else { standard.filter { $0 >= range.mMinimum && $0 <= range.mMaximum }.forEach { rates.insert($0) } }
        }
        return rates.sorted()
    }

    // Stream (physical) format: channels, bit depth
    private var firstStream: AudioObjectID? { CA.array(id, CA.address(kAudioDevicePropertyStreams, scope), as: AudioStreamID.self).first }
    var physicalFormats: [AudioStreamBasicDescription] {
        guard let stream = firstStream else { return [] }
        let rate = sampleRate
        var seen = Set<String>()
        return CA.array(stream, CA.address(kAudioStreamPropertyAvailablePhysicalFormats), as: AudioStreamRangedDescription.self)
            .map(\.mFormat)
            .filter { rate == 0 || $0.mSampleRate == rate || $0.mSampleRate == 0 }
            .filter { seen.insert(Self.describe($0)).inserted }
    }
    var physicalFormat: AudioStreamBasicDescription? {
        get { firstStream.flatMap { CA.get($0, CA.address(kAudioStreamPropertyPhysicalFormat), as: AudioStreamBasicDescription.self) } }
        nonmutating set {
            guard let stream = firstStream, var format = newValue else { return }
            if format.mSampleRate == 0 { format.mSampleRate = sampleRate }
            CA.set(stream, CA.address(kAudioStreamPropertyPhysicalFormat), format)
        }
    }
    var canSetPhysicalFormat: Bool { firstStream.map { CA.isSettable($0, CA.address(kAudioStreamPropertyPhysicalFormat)) } ?? false }

    static func describe(_ f: AudioStreamBasicDescription) -> String {
        let channels = f.mChannelsPerFrame == 1 ? "1 canale" : "\(f.mChannelsPerFrame) canali"
        let isFloat = f.mFormatFlags & kAudioFormatFlagIsFloat != 0
        return "\(channels) · \(f.mBitsPerChannel) bit \(isFloat ? "virgola mobile" : "intero")"
    }

    // I/O buffer size (latency)
    var bufferFrames: UInt32 {
        get { CA.get(id, CA.address(kAudioDevicePropertyBufferFrameSize), as: UInt32.self) ?? 0 }
        nonmutating set { CA.set(id, CA.address(kAudioDevicePropertyBufferFrameSize), newValue) }
    }
    var bufferFrameOptions: [UInt32] {
        guard let range = CA.get(id, CA.address(kAudioDevicePropertyBufferFrameSizeRange), as: AudioValueRange.self) else { return [] }
        return [16, 32, 64, 128, 256, 512, 1024, 2048, 4096].filter { Double($0) >= range.mMinimum && Double($0) <= range.mMaximum }
    }

    // Data source (e.g. internal speakers / headphones)
    var dataSources: [(id: UInt32, name: String)] {
        CA.array(id, CA.address(kAudioDevicePropertyDataSources, scope), as: UInt32.self).map { source in
            (source, CA.translateToString(id, CA.address(kAudioDevicePropertyDataSourceNameForIDCFString, scope), source) ?? "Sorgente \(source)")
        }
    }
    var dataSource: UInt32 {
        get { CA.get(id, CA.address(kAudioDevicePropertyDataSource, scope), as: UInt32.self) ?? 0 }
        nonmutating set { CA.set(id, CA.address(kAudioDevicePropertyDataSource, scope), newValue) }
    }
    var canSetDataSource: Bool { CA.isSettable(id, CA.address(kAudioDevicePropertyDataSource, scope)) }

    // Clock source
    var clockSources: [(id: UInt32, name: String)] {
        CA.array(id, CA.address(kAudioDevicePropertyClockSources, scope), as: UInt32.self).map { source in
            (source, CA.translateToString(id, CA.address(kAudioDevicePropertyClockSourceNameForIDCFString, scope), source) ?? "Clock \(source)")
        }
    }
    var clockSource: UInt32 {
        get { CA.get(id, CA.address(kAudioDevicePropertyClockSource, scope), as: UInt32.self) ?? 0 }
        nonmutating set { CA.set(id, CA.address(kAudioDevicePropertyClockSource, scope), newValue) }
    }

    var latencyFrames: UInt32 { CA.get(id, CA.address(kAudioDevicePropertyLatency, scope), as: UInt32.self) ?? 0 }
}

// MARK: - Cached level

/// One side of a device. Volume and mute are read once per change and cached by the store.
struct ControlKey: Hashable, Sendable {
    let id: AudioObjectID
    let direction: AudioDirection
}

struct ControlState: Equatable, Sendable {
    var hasVolume = false
    var volume: Double = 1
    var hasMute = false
    var muted = false

    init() {}
    init(reading key: ControlKey) {
        let controls = DeviceControls(id: key.id, direction: key.direction)
        hasVolume = controls.hasVolume
        volume = hasVolume ? Double(controls.volume) : 1
        hasMute = controls.hasMute
        muted = hasMute && controls.isMuted
    }
}
