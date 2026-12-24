import SwiftUI

struct EqualizerSection: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice
    private var effects: DeviceEffects { store.effects(for: device) }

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

            Group {
                tone("Bassi", \.bassDB)
                tone("Medi", \.midDB)
                tone("Alti", \.trebleDB)
                tone("Preamplificazione", \.preampDB)
            }
            .disabled(!effects.eqEnabled)
        }
    }

    private func tone(_ title: String, _ key: WritableKeyPath<DeviceEffects, Float> & Sendable) -> some View {
        ValueSlider(title: title, value: effects[keyPath: key], range: DeviceEffects.toneRange, format: Format.dB, neutral: 0) { v in
            store.updateEffects(for: device) { $0[keyPath: key] = v; $0.preset = .custom }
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
            func x(_ f: Double) -> CGFloat { CGFloat(log10(f / 20) / 3) * size.width }      // 20 Hz … 20 kHz

            var grid = Path()
            for db in [-12.0, -6, 0, 6, 12] { grid.move(to: CGPoint(x: 0, y: y(db))); grid.addLine(to: CGPoint(x: size.width, y: y(db))) }
            for f in [100.0, 1000, 10000] { grid.move(to: CGPoint(x: x(f), y: 0)); grid.addLine(to: CGPoint(x: x(f), y: size.height)) }
            context.stroke(grid, with: .style(.quaternary), lineWidth: 0.5)

            var curve = Path()
            let steps = max(Int(size.width / 3), 1)
            let response = effects.responseDB(at: (0...steps).map { 20 * pow(1000, Double($0) / Double(steps)) })
            for (i, dB) in response.enumerated() {
                let point = CGPoint(x: size.width * CGFloat(i) / CGFloat(steps), y: y(dB))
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
                    SystemSlider(axis: .vertical, value: Double(gain), range: -12...12, neutral: 0, step: 1,
                                   label: "\(Format.hertz(MXGraphicBandFrequency(Int32(band)))) hertz", valueLabel: Format.dB(gain)) { v in
                        onChange(band, abs(v) < 0.4 ? 0 : Float(v))
                    }
                    .frame(height: 130)
                    Text(Format.hertz(MXGraphicBandFrequency(Int32(band))))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

struct SpaceSection: View {
    @Environment(MixerStore.self) private var store
    let device: AudioDevice
    private var effects: DeviceEffects { store.effects(for: device) }

    var body: some View {
        Section {
            ValueSlider(title: "Bilanciamento", value: effects.balance, range: -1...1, format: Format.balance,
                        minimumLabel: "S", maximumLabel: "D", neutral: 0) { v in
                store.updateEffects(for: device) { $0.balance = v }
            }
            ValueSlider(title: "Ampiezza stereo", value: effects.width, range: 0...2, format: Format.percent, neutral: 1) { v in
                store.updateEffects(for: device) { $0.width = v }
            }
            .disabled(effects.mono)
            Toggle("Audio mono", isOn: Binding(get: { effects.mono }, set: { on in store.updateEffects(for: device) { $0.mono = on } }))
            Toggle(isOn: Binding(get: { effects.limiter }, set: { on in store.updateEffects(for: device) { $0.limiter = on } })) {
                Text("Limitatore")
                Text("Evita la distorsione oltre il 100 % e con l'equalizzatore.")
            }
        } header: {
            Text("Stereo e protezione")
        } footer: {
            HStack {
                Spacer()
                Button("Ripristina effetti") { store.updateEffects(for: device) { $0 = DeviceEffects() } }
                    .disabled(effects == DeviceEffects())
            }
        }
    }
}
