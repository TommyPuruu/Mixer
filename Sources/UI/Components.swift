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

/// Peak meter, refreshed only while visible and `active`.
struct LevelMeter: View {
    var axis: Axis = .horizontal
    var active = true
    let read: () -> Float

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { _ in
            let level = active ? VolumeMath.meterFraction(read()) : 0
            let vertical = axis == .vertical
            GeometryReader { geo in
                ZStack(alignment: vertical ? .bottom : .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(LinearGradient(stops: [.init(color: .green, location: 0.7), .init(color: .yellow, location: 0.88), .init(color: .orange, location: 1)],
                                             startPoint: vertical ? .bottom : .leading, endPoint: vertical ? .top : .trailing))
                        .mask(alignment: vertical ? .bottom : .leading) {
                            Rectangle().frame(width: vertical ? nil : geo.size.width * level, height: vertical ? geo.size.height * level : nil)
                        }
                }
            }
            .frame(width: vertical ? 6 : nil, height: vertical ? nil : 3)
        }
        .accessibilityHidden(true)
    }
}

/// Channel strip of one app: level, vertical fader with its meter, mute, padlock, icon and name.
struct AppStrip: View {
    @Environment(MixerStore.self) private var store
    let app: AudioApp
    var length: CGFloat = 160

    var body: some View {
        let muted = store.isMuted(app.id)
        let volume = store.volume(for: app.id)
        let limit = store.limit(.app(app.id))
        let boosted = volume > 1.0005
        VStack(spacing: 8) {
            Text(VolumeMath.percent(volume))
                .font(.callout.monospacedDigit())
                .foregroundStyle(boosted ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            HStack(spacing: 8) {
                VerticalSlider(value: Binding(get: { Float(min(volume, limit)) }, set: { new in
                    // Snap to exactly 100 % so routing can switch itself off.
                    store.setVolume(limit > 1 && abs(new - 1) < 0.025 ? 1 : Double(new), for: app.id)
                }), range: 0...Float(limit), length: length, step: 0.05, mark: limit > 1 ? 1 : nil)
                .tint(boosted ? .orange : nil)
                .opacity(muted ? 0.45 : 1)
                .accessibilityLabel("Volume di \(app.name)")
                .accessibilityValue(VolumeMath.percent(volume))
                LevelMeter(axis: .vertical, active: app.isPlaying) { store.peak(app: app.id) }
                    .frame(height: length - 18)
            }
            HStack(spacing: 4) {
                MuteButton(muted: muted, level: volume) { store.setMuted(!muted, for: app.id) }
                LockButton(target: .app(app.id))
            }
            AppIcon(pid: app.pid, size: 28)
            Text(app.name).font(.caption).lineLimit(1).truncationMode(.tail)
        }
        .frame(width: 84)
        .opacity(app.isPlaying ? 1 : 0.7)
        .help(app.isPlaying ? "\(app.name) · In riproduzione" : "\(app.name) · In pausa")
        .contextMenu {
            Button("Ripristina 100 %") { store.resetApp(app.id) }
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
    /// Short form for tight columns: no unit.
    static func gain(_ v: Float) -> String { dB(v).replacingOccurrences(of: " dB", with: "") }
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
