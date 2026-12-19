import SwiftUI

struct EqualizerSection: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice
    let effects: DeviceEffects

    var body: some View {
        Section("Equalizzatore") {
            Toggle("Equalizzatore", isOn: Binding(get: { effects.eqEnabled }, set: { on in store.updateEffects(for: device) { $0.eqEnabled = on } }))
            Picker("Preimpostazione", selection: Binding(get: { effects.preset }, set: { preset in
                store.updateEffects(for: device) { $0.apply(preset) }
            })) {
                ForEach(EQPreset.allCases.filter { $0 != .custom }) { Text($0.title).tag($0) }
                if effects.preset == .custom { Divider(); Text(EQPreset.custom.title).tag(EQPreset.custom) }
            }
            .disabled(!effects.eqEnabled)

            VStack(spacing: 10) {
                EQCurve(effects: effects)
                    .frame(height: 90)
                GraphicEQ(effects: effects) { band, value in
                    store.updateEffects(for: device) { $0.bandsDB[band] = value; $0.preset = .custom }
                }
            }
            .padding(.vertical, 6)
            .disabled(!effects.eqEnabled)
            .opacity(effects.eqEnabled ? 1 : 0.5)

            ValueSlider(title: "Preamplificazione", value: effects.preampDB, range: -12...12, format: Format.dB, neutral: 0) { v in
                store.updateEffects(for: device) { $0.preampDB = v; $0.preset = .custom }
            }
            .disabled(!effects.eqEnabled)
        }
    }
}

/// Frequency response drawn from the same biquads the audio engine runs.
struct EQCurve: View {
    let effects: DeviceEffects

    var body: some View {
        Canvas { context, size in
            let range: Double = 15
            func y(_ db: Double) -> CGFloat { size.height / 2 - CGFloat(max(min(db, range), -range) / range) * (size.height / 2 - 4) }
            func x(_ f: Double) -> CGFloat { CGFloat(log10(f / 20) / log10(20000.0 / 20)) * size.width }

            var grid = Path()
            for db in [-12.0, -6, 0, 6, 12] { grid.move(to: CGPoint(x: 0, y: y(db))); grid.addLine(to: CGPoint(x: size.width, y: y(db))) }
            for f in [100.0, 1000, 10000] { grid.move(to: CGPoint(x: x(f), y: 0)); grid.addLine(to: CGPoint(x: x(f), y: size.height)) }
            context.stroke(grid, with: .style(.quaternary), lineWidth: 0.5)

            var curve = Path()
            let steps = Int(size.width / 2)
            for i in 0...max(steps, 1) {
                let f = 20 * pow(1000, Double(i) / Double(max(steps, 1)))
                let point = CGPoint(x: x(f), y: y(effects.eqEnabled ? effects.responseDB(at: f) : 0))
                i == 0 ? curve.move(to: point) : curve.addLine(to: point)
            }
            var fill = curve
            fill.addLine(to: CGPoint(x: size.width, y: y(0)))
            fill.addLine(to: CGPoint(x: 0, y: y(0)))
            fill.closeSubpath()
            context.fill(fill, with: .style(.tint.opacity(0.15)))
            context.stroke(curve, with: .style(.tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityLabel("Curva dell'equalizzatore")
    }
}

/// Ten vertical band sliders (31 Hz – 16 kHz).
struct GraphicEQ: View {
    let effects: DeviceEffects
    let onChange: (Int, Float) -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            VStack {
                Text("+12").frame(maxHeight: .infinity, alignment: .top)
                Text("0")
                Text("−12").frame(maxHeight: .infinity, alignment: .bottom)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.tertiary)
            .frame(width: 26, height: 130)
            .padding(.bottom, 20)
            .accessibilityHidden(true)

            ForEach(0..<DeviceEffects.bandCount, id: \.self) { band in
                let gain = effects.band(band)
                VStack(spacing: 6) {
                    Text(Format.gain(gain))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(gain == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                        .lineLimit(1).fixedSize()
                        .accessibilityHidden(true)
                    VerticalSlider(value: Binding(get: { effects.band(band) }, set: { v in onChange(band, abs(v) < 0.4 ? 0 : v) }),
                                   range: DeviceEffects.toneRange)
                        .help("\(Format.hertz(MXGraphicBandFrequency(Int32(band)))) Hz: \(Format.dB(effects.band(band)))")
                        .accessibilityLabel("\(Format.hertz(MXGraphicBandFrequency(Int32(band)))) hertz")
                        .accessibilityValue(Format.dB(effects.band(band)))
                    Text(Format.hertz(MXGraphicBandFrequency(Int32(band))))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Vertical slider drawn like the system one. (A rotated `Slider` only looks vertical: AppKit still
/// tracks the mouse horizontally, so it jumps to an end and gets stuck.)
struct VerticalSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    var length: CGFloat = 130
    var step: Float = 1
    var mark: Float?                 // reference tick, e.g. 100 %

    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool
    private let knob: CGFloat = 18

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, usable = geo.size.height - knob
            let y = position(of: value, usable: usable)
            let zero = position(of: min(max(0, range.lowerBound), range.upperBound), usable: usable)
            ZStack {
                Capsule().fill(.quaternary)
                    .frame(width: 4, height: usable)
                    .position(x: w / 2, y: geo.size.height / 2)
                if let mark {
                    Capsule().fill(.secondary)
                        .frame(width: 14, height: 1.5)
                        .position(x: w / 2, y: position(of: mark, usable: usable))
                }
                Capsule().fill(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .frame(width: 4, height: abs(y - zero))
                    .position(x: w / 2, y: (y + zero) / 2)
                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .overlay(Circle().stroke(.tint.opacity(focused ? 0.5 : 0), lineWidth: 3))
                    .frame(width: knob, height: knob)
                    .position(x: w / 2, y: y)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                focused = true
                let fraction = 1 - Float((drag.location.y - knob / 2) / max(usable, 1))
                let span = range.upperBound - range.lowerBound
                value = min(max(range.lowerBound + fraction * span, range.lowerBound), range.upperBound)
            })
        }
        .frame(width: 24, height: length)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            nudge(press.key == .upArrow ? step : -step)
            return .handled
        }
        .accessibilityElement()
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(step)
            case .decrement: nudge(-step)
            @unknown default: break
            }
        }
    }

    private func nudge(_ amount: Float) { value = min(max(value + amount, range.lowerBound), range.upperBound) }

    private func position(of v: Float, usable: CGFloat) -> CGFloat {
        let fraction = CGFloat((v - range.lowerBound) / (range.upperBound - range.lowerBound))
        return knob / 2 + (1 - fraction) * usable
    }
}

struct ToneSection: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice
    let effects: DeviceEffects

    var body: some View {
        Section {
            slider("Bassi", \.bassDB, "100 Hz")
            slider("Medi", \.midDB, "1 kHz")
            slider("Alti", \.trebleDB, "9 kHz")
        } header: {
            Text("Tono")
        } footer: {
            Text("I controlli di tono fanno parte dell'equalizzatore e sono attivi quando è acceso.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(!effects.eqEnabled)
    }

    private func slider(_ title: String, _ key: WritableKeyPath<DeviceEffects, Float>, _ hint: String) -> some View {
        ValueSlider(title: title, value: effects[keyPath: key], range: DeviceEffects.toneRange, format: Format.dB,
                    minimumLabel: "−", maximumLabel: "+", neutral: 0) { v in
            store.updateEffects(for: device) { $0[keyPath: key] = v; $0.preset = .custom }
        }
        .help("\(title) · \(hint)")
    }
}

struct SpaceSection: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice
    let effects: DeviceEffects

    var body: some View {
        Section("Spazialità") {
            ValueSlider(title: "Bilanciamento", value: effects.balance, range: -1...1, format: Format.balance,
                        minimumLabel: "S", maximumLabel: "D", neutral: 0) { v in
                store.updateEffects(for: device) { $0.balance = v }
            }
            ValueSlider(title: "Ampiezza stereo", value: effects.width, range: 0...2, format: Format.percent, neutral: 1) { v in
                store.updateEffects(for: device) { $0.width = v }
            }
            .disabled(effects.mono)
            Toggle(isOn: Binding(get: { effects.mono }, set: { on in store.updateEffects(for: device) { $0.mono = on } })) {
                Text("Audio mono")
                Text("Riproduce lo stesso suono su entrambi i canali.")
            }
        }
    }
}
