import AppKit
import SwiftUI

/// Volume slider 0…100 % (or 0…200 % when the boost is unlocked) with a percentage readout.
struct LevelSlider: View {
    let value: Double
    var limit: Double = 1
    var muted = false
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: Binding(get: { min(value, limit) }, set: { new in
                // Snap to exactly 100 % so routing can switch itself off.
                onChange(limit > 1 && abs(new - 1) < 0.025 ? 1 : new)
            }), in: 0...limit)
            .frame(maxWidth: .infinity)
            .tint(value > 1.0005 ? .orange : nil)
            .opacity(muted ? 0.45 : 1)
            Text(VolumeMath.percent(value))
                .font(.callout.monospacedDigit())
                .foregroundStyle(value > 1.0005 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .frame(width: 48, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Mute toggle drawn as a speaker / microphone glyph.
struct MuteButton: View {
    let muted: Bool
    var level: Double = 1
    var microphone = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22)
                .foregroundStyle(muted ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.borderless)
        .help(muted ? "Riattiva audio" : "Disattiva audio")
        .accessibilityLabel(muted ? "Riattiva audio" : "Disattiva audio")
    }

    private var symbol: String {
        if microphone { return muted ? "mic.slash.fill" : "mic.fill" }
        if muted || level == 0 { return "speaker.slash.fill" }
        return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// Small horizontal peak meter, refreshed only while visible.
struct LevelMeter: View {
    let read: () -> Float

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { _ in
            let level = CGFloat(min(max(read(), 0), 1))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(LinearGradient(colors: [.green, .green, .yellow, .orange], startPoint: .leading, endPoint: .trailing))
                        .mask(alignment: .leading) { Capsule().frame(width: geo.size.width * level) }
                }
            }
            .frame(height: 3)
        }
        .accessibilityHidden(true)
    }
}

/// Icon of a running application.
struct AppIcon: View {
    let pid: pid_t
    var size: CGFloat = 22

    var body: some View {
        if let icon = NSRunningApplication(processIdentifier: pid)?.icon {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed").font(.system(size: size * 0.8)).frame(width: size, height: size)
        }
    }
}

/// Labelled slider with a value readout used by the effect sections.
struct ValueSlider: View {
    let title: String
    let value: Float
    let range: ClosedRange<Float>
    let format: (Float) -> String
    var minimumLabel: String?
    var maximumLabel: String?
    var neutral: Float?
    let onChange: (Float) -> Void

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: Binding(get: { value }, set: { new in
                    if let neutral, abs(new - neutral) < (range.upperBound - range.lowerBound) * 0.015 { onChange(neutral) } else { onChange(new) }
                }), in: range) {
                    Text(title)
                } minimumValueLabel: {
                    Text(minimumLabel ?? "").font(.caption).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text(maximumLabel ?? "").font(.caption).foregroundStyle(.secondary)
                }
                .labelsHidden()
                Text(format(value))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .trailing)
            }
        }
    }
}

enum Format {
    static func dB(_ v: Float) -> String {
        let r = (v * 10).rounded() / 10
        return r == 0 ? "0 dB" : String(format: "%+.1f dB", r)
    }
    static func percent(_ v: Float) -> String { "\(Int((v * 100).rounded())) %" }
    static func balance(_ v: Float) -> String {
        let p = Int((abs(v) * 100).rounded())
        return p == 0 ? "Centro" : v < 0 ? "S \(p) %" : "D \(p) %"
    }
    static func hertz(_ f: Float) -> String { f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))" }
    static func sampleRate(_ r: Double) -> String {
        r.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(r / 1000)) kHz" : String(format: "%.1f kHz", r / 1000)
    }
}
