import Foundation

/// Pure rules behind the volume controls (kept separate so they can be unit tested).
enum VolumeMath {
    /// Highest level a slider can reach. 100 % is the hardware maximum; above it Mixer adds software gain.
    static func limit(boostUnlocked: Bool) -> Double { boostUnlocked ? 2 : 1 }

    static func clamp(_ value: Double, boostUnlocked: Bool) -> Double {
        value < 0.005 ? 0 : min(value, limit(boostUnlocked: boostUnlocked))      // what reads "0 %" is silent
    }

    /// Splits a master level (0…2) into the device's own volume and Mixer's extra gain.
    /// Devices without a volume control are driven entirely in software.
    static func split(master: Double, deviceHasVolume: Bool) -> (hardware: Double, software: Double) {
        let level = max(master, 0)
        guard deviceHasVolume else { return (1, level) }
        return level <= 1 ? (level, 1) : (1, level)
    }

    /// Master level shown when the device volume changes outside Mixer (keyboard keys, Control Center).
    static func masterAfterExternalChange(hardware: Double, currentMaster: Double) -> Double {
        if currentMaster > 1 && hardware >= 0.999 { return currentMaster }   // still at full volume: keep the boost
        return hardware
    }

    /// Position of a linear peak on a meter that spans -50 … 0 dB, closer to what the ear perceives.
    static func meterFraction(_ peak: Float) -> Double {
        guard peak > 0 else { return 0 }
        return min(max((20 * log10(Double(peak)) + 50) / 50, 0), 1)
    }

    /// Around 100 % the slider holds at exactly 100 %, so the audio goes back to macOS untouched.
    static func snapToUnity(_ value: Double, limit: Double) -> Double {
        abs(value - 1) < (limit > 1 ? 0.025 : 0.01) ? 1 : value
    }

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded())) %" }
}
