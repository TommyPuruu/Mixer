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
            SystemSlider(value: min(value, limit), range: 0...limit, tint: value > 1.0005 ? .systemOrange : nil,
                         label: "Volume", valueLabel: VolumeMath.percent(value)) { new in
                onChange(VolumeMath.snapToUnity(new, limit: limit))
            }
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

/// Padlock of one app or output: open lets that item alone reach 200 %.
struct LockButton: View {
    @Environment(MixerStore.self) private var store
    let target: BoostTarget

    var body: some View {
        let open = store.isUnlocked(target)
        Button { withAnimation(.snappy) { store.setUnlocked(!open, target) } } label: {
            Image(systemName: open ? "lock.open.fill" : "lock.fill")
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 20)
                .foregroundStyle(open ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.borderless)
        .help(open ? "Può arrivare al 200 %. Fai clic per limitarlo al 100 %." : "Limitato al 100 %. Fai clic per consentire fino al 200 %.")
        .accessibilityLabel("Limite al 100 %")
        .accessibilityValue(open ? "Sbloccato" : "Bloccato")
    }
}

/// Inputs stop at their hardware maximum, so their padlock explains why instead of opening.
struct MicrophoneLock: View {
    @State private var explaining = false

    var body: some View {
        Button { explaining = true } label: {
            Image(systemName: "lock.fill").frame(width: 20).foregroundStyle(.tertiary)
        }
        .buttonStyle(.borderless)
        .help("Limitato al 100 %")
        .accessibilityLabel("Limite al 100 %")
        .accessibilityValue("Bloccato")
        .popover(isPresented: $explaining) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Limite dell'hardware").font(.headline)
                Text("macOS non permette a un'app di amplificare un microfono oltre il 100 % per le altre app: serve un driver audio virtuale, che Mixer non installa.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 280)
        }
    }
}

/// Channel of one app: level, vertical fader with its meter, mute, padlock, icon and name.
struct AppStrip: View {
    @Environment(MixerStore.self) private var store
    let app: AudioApp
    /// Menu bar size: shorter, and the name is left to the tooltip.
    var compact = false

    var body: some View {
        let muted = store.isMuted(app.id)
        let volume = store.volume(for: app.id)
        let limit = store.limit(.app(app.id))
        let boosted = volume > 1.0005
        VStack(spacing: compact ? 4 : 8) {
            Text(VolumeMath.percent(volume))
                .font(compact ? .caption.monospacedDigit() : .callout.monospacedDigit())
                .foregroundStyle(boosted ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            HStack(spacing: compact ? 3 : 6) {
                SystemSlider(axis: .vertical, value: min(volume, limit), range: 0...limit, tint: boosted ? .systemOrange : nil,
                               label: "Volume di \(app.name)", valueLabel: VolumeMath.percent(volume)) { new in
                    store.setVolume(VolumeMath.snapToUnity(new, limit: limit), for: app.id)
                }
                .opacity(muted ? 0.45 : 1)
                LevelMeter(axis: .vertical, active: app.isPlaying) { store.peak(app: app.id) }
                    .padding(.vertical, 6)
            }
            .frame(height: compact ? 92 : 170)
            HStack(spacing: compact ? 0 : 4) {
                MuteButton(muted: muted, level: volume) { store.setMuted(!muted, for: app.id) }
                LockButton(target: .app(app.id))
            }
            .controlSize(compact ? .small : .regular)
            AppIcon(app: app, size: compact ? 22 : 28)
            if !compact {
                Text(app.name).font(.caption).lineLimit(1).truncationMode(.tail)
            }
        }
        .frame(width: compact ? 50 : 84)
        .opacity(app.isPlaying ? 1 : 0.6)
        .help(app.isPlaying ? app.name : "\(app.name) (in pausa)")
        .contextMenu {
            Button("Ripristina al 100 %") { store.resetApp(app.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.name)
    }
}

/// Tells the store whether the meters around it are really on screen (not closed, minimised or covered).
struct MeterVisibility: NSViewRepresentable {
    let store: MixerStore

    func makeNSView(context: Context) -> Probe { Probe(store: store) }
    func updateNSView(_ view: Probe, context: Context) {}
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }

    final class Probe: NSView {
        private let store: MixerStore
        private let token = UUID()
        private var reported = false

        init(store: MixerStore) {
            self.store = store
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            refresh()
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            report(false)
        }

        @objc private func refresh() { report(window?.occlusionState.contains(.visible) ?? false) }

        private func report(_ visible: Bool) {
            guard visible != reported else { return }
            reported = visible
            let store = store, token = token
            Task { @MainActor in store.setMeters(token, visible: visible) }   // not while SwiftUI is updating
        }
    }
}

/// Icon of a running application, looked up once.
struct AppIcon: View {
    let app: AudioApp
    var size: CGFloat = 22
    @MainActor private static var cache: [String: NSImage] = [:]

    var body: some View {
        if let icon = Self.icon(for: app) {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: app.isSystemSounds ? "bell.fill" : "app.dashed").font(.system(size: size * 0.7)).foregroundStyle(.secondary).frame(width: size, height: size)
        }
    }

    private static func icon(for app: AudioApp) -> NSImage? {
        if let icon = cache[app.id] { return icon }
        let icon = NSRunningApplication(processIdentifier: app.pid)?.icon
        cache[app.id] = icon
        return icon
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
                if let minimumLabel { Text(minimumLabel).font(.caption).foregroundStyle(.secondary) }
                SystemSlider(value: Double(value), range: Double(range.lowerBound)...Double(range.upperBound), neutral: neutral.map(Double.init),
                             step: Double(range.upperBound - range.lowerBound) / 24, label: title, valueLabel: format(value)) { new in
                    let new = Float(new)
                    if let neutral, abs(new - neutral) < (range.upperBound - range.lowerBound) * 0.015 { onChange(neutral) } else { onChange(new) }
                }
                if let maximumLabel { Text(maximumLabel).font(.caption).foregroundStyle(.secondary) }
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
        return r == 0 ? "0 dB" : String(format: "%+.1f dB", locale: .current, r).replacingOccurrences(of: "-", with: "−")
    }
    /// Short form for tight columns: no unit.
    static func gain(_ v: Float) -> String { dB(v).replacingOccurrences(of: " dB", with: "") }
    static func percent(_ v: Float) -> String { "\(Int((v * 100).rounded())) %" }
    static func balance(_ v: Float) -> String {
        let p = Int((abs(v) * 100).rounded())
        return p == 0 ? "Centro" : v < 0 ? "S \(p) %" : "D \(p) %"
    }
    static func hertz(_ f: Float) -> String { f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))" }
    static func sampleRate(_ r: Double) -> String {
        r.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(r / 1000)) kHz" : String(format: "%.1f kHz", locale: .current, r / 1000)
    }
}
