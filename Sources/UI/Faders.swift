import AppKit
import QuartzCore
import SwiftUI

/// The system slider with its Liquid Glass knob, straight from AppKit. SwiftUI's own `Slider` has no
/// vertical form, and inside a form it lays out the whole page again at every movement.
struct SystemSlider: NSViewRepresentable {
    var axis: Axis = .horizontal
    let value: Double
    let range: ClosedRange<Double>
    var neutral: Double?             // the track fills from here, e.g. 0 dB
    var step: Double = 0.05          // arrow keys
    var tint: NSColor?
    let label: String
    let valueLabel: String
    let onChange: (Double) -> Void

    @Environment(\.isEnabled) private var isEnabled

    func makeNSView(context: Context) -> StepSlider {
        let slider = StepSlider()
        slider.isVertical = axis == .vertical
        slider.isContinuous = true
        slider.target = slider
        slider.action = #selector(StepSlider.moved)
        for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            slider.setContentHuggingPriority(.defaultLow, for: orientation)
            slider.setContentCompressionResistancePriority(.defaultLow, for: orientation)
        }
        return slider
    }

    func updateNSView(_ slider: StepSlider, context: Context) {
        slider.onChange = onChange
        slider.step = step
        if slider.minValue != range.lowerBound { slider.minValue = range.lowerBound }
        if slider.maxValue != range.upperBound { slider.maxValue = range.upperBound }
        if #available(macOS 26.0, *), let neutral, slider.neutralValue != neutral { slider.neutralValue = neutral }
        if slider.doubleValue != value { slider.doubleValue = value }
        if slider.trackFillColor != tint { slider.trackFillColor = tint }
        if slider.isEnabled != isEnabled { slider.isEnabled = isEnabled }
        slider.setAccessibilityLabel(label)
        slider.setAccessibilityValueDescription(valueLabel)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StepSlider, context: Context) -> CGSize? {
        // Fixed: asking the slider for its knob size here re-enters SwiftUI's layout and crashes.
        axis == .vertical ? CGSize(width: 24, height: proposal.height ?? 130) : CGSize(width: proposal.width ?? 200, height: 24)
    }

    final class StepSlider: NSSlider {
        var onChange: ((Double) -> Void)?
        var step = 0.05

        @objc func moved() { onChange?(doubleValue) }

        override func keyDown(with event: NSEvent) {
            switch event.specialKey {
            case .upArrow, .rightArrow: nudge(step)
            case .downArrow, .leftArrow: nudge(-step)
            default: super.keyDown(with: event)
            }
        }

        override func accessibilityPerformIncrement() -> Bool { nudge(step); return true }
        override func accessibilityPerformDecrement() -> Bool { nudge(-step); return true }

        private func nudge(_ amount: Double) {
            doubleValue = min(max(doubleValue + amount, minValue), maxValue)
            moved()
        }
    }
}

/// Peak meter drawn by Core Animation: 30 updates a second without going through SwiftUI, and none
/// while nothing plays or the window is out of sight.
struct LevelMeter: NSViewRepresentable {
    var axis: Axis = .horizontal
    var active = true
    let read: @MainActor () -> Float

    func makeNSView(context: Context) -> MeterView { MeterView(vertical: axis == .vertical) }

    func updateNSView(_ view: MeterView, context: Context) {
        view.read = read
        view.active = active
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MeterView, context: Context) -> CGSize? {
        axis == .vertical ? CGSize(width: 4, height: proposal.height ?? 100) : CGSize(width: proposal.width ?? 100, height: 4)
    }

    static func dismantleNSView(_ view: MeterView, coordinator: ()) { view.stop() }

    final class MeterView: NSView {
        var read: @MainActor () -> Float = { 0 }
        var active = false { didSet { if active != oldValue { refreshLink() } } }

        private let vertical: Bool
        private let track = CALayer(), bar = CAGradientLayer(), reveal = CALayer()
        private var link: CADisplayLink?
        private var level: CGFloat = 0

        init(vertical: Bool) {
            self.vertical = vertical
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            bar.locations = [0.7, 0.88, 1]
            bar.startPoint = CGPoint(x: 0, y: 0)
            bar.endPoint = vertical ? CGPoint(x: 0, y: 1) : CGPoint(x: 1, y: 0)
            reveal.backgroundColor = .black
            bar.mask = reveal
            layer?.addSublayer(track)
            layer?.addSublayer(bar)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = min(bounds.width, bounds.height) / 2
            track.frame = bounds
            bar.frame = bounds
            show(level)
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            colour()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            colour()
            refreshLink()
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        private func colour() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                track.backgroundColor = NSColor.quaternaryLabelColor.cgColor
                bar.colors = [NSColor.systemGreen.cgColor, NSColor.systemYellow.cgColor, NSColor.systemOrange.cgColor]
            }
        }

        private func refreshLink() {
            stop()
            guard active, window != nil else { set(0); return }
            let link = displayLink(target: self, selector: #selector(tick))   // pauses by itself when not visible
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)                             // keeps moving during a drag
            self.link = link
        }

        @objc private func tick() { set(VolumeMath.meterFraction(read())) }

        private func set(_ new: CGFloat) {
            guard abs(new - level) > 0.002 || (new == 0 && level != 0) else { return }
            level = new
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            show(new)
            CATransaction.commit()
        }

        private func show(_ level: CGFloat) {
            reveal.frame = vertical ? CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height * level)
                                     : CGRect(x: 0, y: 0, width: bounds.width * level, height: bounds.height)
        }
    }
}
