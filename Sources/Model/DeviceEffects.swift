import Foundation

/// Sound settings Mixer applies to one output device (stored per device UID).
struct DeviceEffects: Codable, Equatable, Sendable {
    var eqEnabled = false
    var preset: EQPreset = .flat
    var preampDB: Float = 0
    var bassDB: Float = 0
    var midDB: Float = 0
    var trebleDB: Float = 0
    var bandsDB: [Float] = Array(repeating: 0, count: Int(MX_GRAPHIC_BANDS))
    var balance: Float = 0
    var width: Float = 1
    var mono = false
    var limiter = true

    static let bandCount = Int(MX_GRAPHIC_BANDS)
    static let toneRange: ClosedRange<Float> = -12...12

    /// True when the settings leave the sound untouched, so no routing is needed for them.
    var isNeutral: Bool {
        let eqNeutral = !eqEnabled || (preampDB == 0 && bassDB == 0 && midDB == 0 && trebleDB == 0 && bandsDB.allSatisfy { $0 == 0 })
        return eqNeutral && balance == 0 && abs(width - 1) < 0.001 && !mono
    }

    mutating func apply(_ preset: EQPreset) {
        self.preset = preset
        let values = preset.values
        bassDB = values.bass; midDB = values.mid; trebleDB = values.treble
        bandsDB = values.bands
        preampDB = values.preamp
        if preset != .flat { eqEnabled = true }
    }

    func band(_ i: Int) -> Float { i < bandsDB.count ? bandsDB[i] : 0 }

    func write(into p: inout MXParams) {
        p.eqEnabled = eqEnabled
        p.preampDB = preampDB
        p.bassDB = bassDB; p.midDB = midDB; p.trebleDB = trebleDB
        withUnsafeMutableBytes(of: &p.bandDB) { raw in
            let b = raw.bindMemory(to: Float.self)
            for i in 0..<min(b.count, bandsDB.count) { b[i] = bandsDB[i] }
        }
        p.balance = balance
        p.width = mono ? 0 : width
        p.mono = mono
        p.limiter = limiter
    }

    /// Magnitude of the EQ at `frequency` in dB, computed with the same filters the audio engine runs.
    func responseDB(at frequency: Double, sampleRate: Double = 48000) -> Double {
        var p = MXParams()
        MXParamsInitDefault(&p)
        write(into: &p)
        return MXEqualizerResponseDB(&p, sampleRate, frequency)
    }

    func responseDB(at frequencies: [Double], sampleRate: Double = 48000) -> [Double] {
        var p = MXParams()
        MXParamsInitDefault(&p)
        write(into: &p)
        var result = [Double](repeating: 0, count: frequencies.count)
        MXEqualizerResponse(&p, sampleRate, frequencies, &result, Int32(frequencies.count))
        return result
    }

    // Decoding tolerates settings saved by older versions.
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DeviceEffects()
        eqEnabled = try c.decodeIfPresent(Bool.self, forKey: .eqEnabled) ?? d.eqEnabled
        preset = (try? c.decodeIfPresent(EQPreset.self, forKey: .preset)) ?? .custom
        preampDB = try c.decodeIfPresent(Float.self, forKey: .preampDB) ?? 0
        bassDB = try c.decodeIfPresent(Float.self, forKey: .bassDB) ?? 0
        midDB = try c.decodeIfPresent(Float.self, forKey: .midDB) ?? 0
        trebleDB = try c.decodeIfPresent(Float.self, forKey: .trebleDB) ?? 0
        let bands = try c.decodeIfPresent([Float].self, forKey: .bandsDB) ?? []
        bandsDB = (bands + Array(repeating: 0, count: Self.bandCount)).prefix(Self.bandCount).map { $0 }
        balance = try c.decodeIfPresent(Float.self, forKey: .balance) ?? 0
        width = try c.decodeIfPresent(Float.self, forKey: .width) ?? 1
        mono = try c.decodeIfPresent(Bool.self, forKey: .mono) ?? false
        limiter = try c.decodeIfPresent(Bool.self, forKey: .limiter) ?? true
    }
}

enum EQPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case flat, bassBoost, bassReducer, trebleBoost, vocal, loudness, acoustic, electronic, classical, podcast, lateNight, smallSpeakers, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flat: "Neutro"
        case .bassBoost: "Bassi potenziati"
        case .bassReducer: "Bassi ridotti"
        case .trebleBoost: "Alti potenziati"
        case .vocal: "Voce"
        case .loudness: "Loudness"
        case .acoustic: "Acustica"
        case .electronic: "Elettronica"
        case .classical: "Classica"
        case .podcast: "Podcast"
        case .lateNight: "Notte"
        case .smallSpeakers: "Altoparlanti piccoli"
        case .custom: "Personalizzato"
        }
    }

    /// bands: 31, 62, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz
    var values: (preamp: Float, bass: Float, mid: Float, treble: Float, bands: [Float]) {
        switch self {
        case .flat, .custom: (0, 0, 0, 0, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        case .bassBoost: (-5, 5, 0, 0, [4, 3.5, 2.5, 1, 0, 0, 0, 0, 0, 0])
        case .bassReducer: (0, -5, 0, 0, [-4, -3.5, -2.5, -1, 0, 0, 0, 0, 0, 0])
        case .trebleBoost: (-5, 0, 0, 5, [0, 0, 0, 0, 0, 0.5, 1.5, 3, 4, 4.5])
        case .vocal: (-2, -2, 3, 1, [-2, -1.5, -1, 1, 2.5, 3, 2.5, 1.5, 0, -1])
        case .loudness: (-4, 5, 0, 4, [4, 3, 1, 0, -1, 0, 0, 1, 3, 4])
        case .acoustic: (-2, 2, 1, 2, [3, 3, 2, 0.5, 1, 1, 2, 2.5, 2, 1.5])
        case .electronic: (-3, 4, -1, 3, [4, 3.5, 1, 0, -1.5, 1, 0.5, 1, 3, 4])
        case .classical: (-2, 2, 0, 2, [3, 2.5, 1.5, 1, -1, -1, 0, 1.5, 2, 3])
        case .podcast: (-1, -3, 3, 0, [-6, -4, -1, 1, 2, 3, 2.5, 1, -1, -3])
        case .lateNight: (0, -4, 2, -2, [-5, -4, -2, 0, 1, 2, 1.5, 0, -1.5, -3])
        case .smallSpeakers: (-4, 4, 0, 1, [0, 4, 4, 2, 0, 0, 0, 1, 1.5, 1])
        }
    }
}

extension MXParams {
    mutating func setSourceGain(_ index: Int, _ gain: Float) {
        withUnsafeMutableBytes(of: &sourceGain) { raw in
            let g = raw.bindMemory(to: Float.self)
            if index >= 0 && index < g.count { g[index] = gain }
        }
    }
}
