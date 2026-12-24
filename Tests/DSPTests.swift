import CoreAudio
import XCTest
@testable import Mixer

/// Builds AudioBufferLists of Float32 for the render tests.
final class Buffers {
    let list: UnsafeMutableAudioBufferListPointer
    private var storage: [UnsafeMutablePointer<Float>] = []

    /// `layout` = channels per buffer (e.g. [2] interleaved stereo, [1, 1] non-interleaved).
    init(frames: Int, layout: [Int], fill: (_ buffer: Int, _ frame: Int, _ channel: Int) -> Float = { _, _, _ in 0 }) {
        list = AudioBufferList.allocate(maximumBuffers: layout.count)
        for (b, channels) in layout.enumerated() {
            let data = UnsafeMutablePointer<Float>.allocate(capacity: frames * channels)
            for f in 0..<frames { for c in 0..<channels { data[f * channels + c] = fill(b, f, c) } }
            storage.append(data)
            list[b] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: data)
        }
    }

    func sample(_ buffer: Int, _ frame: Int, _ channel: Int = 0) -> Float {
        let channels = Int(list[buffer].mNumberChannels)
        return storage[buffer][frame * channels + channel]
    }

    deinit {
        storage.forEach { $0.deallocate() }
        free(list.unsafeMutablePointer)
    }
}

final class DSPTests: XCTestCase {
    let rate = 48000.0
    var engine: OpaquePointer!

    override func setUp() { engine = MXEngineCreate(rate) }
    override func tearDown() { MXEngineDestroy(engine) }

    /// An app at 0 % must leave true digital silence, with no residue from filters or limiter.
    func testZeroGainIsDigitalSilence() {
        let frames = 512
        let loud = Buffers(frames: frames, layout: [2]) { _, f, _ in Float(sin(Double(f) * 0.0288)) }
        _ = render(params(), input: loud, frames: frames, times: 20)
        let quiet = params { $0.setSourceGain(0, 0) }
        _ = render(quiet, input: loud, frames: frames)                 // fades out within this buffer
        let out = render(quiet, input: loud, frames: frames)
        for f in 0..<frames { XCTAssertEqual(out.sample(0, f, 0), 0); XCTAssertEqual(out.sample(0, f, 1), 0) }
    }

    func params(sources: [Int] = [1], configure: (inout MXParams) -> Void = { _ in }) -> MXParams {
        var p = MXParams()
        MXParamsInitDefault(&p)
        p.sourceCount = Int32(sources.count)
        withUnsafeMutableBytes(of: &p.sourceBuffers) { raw in
            let b = raw.bindMemory(to: Int32.self)
            for (i, n) in sources.enumerated() { b[i] = Int32(n) }
        }
        configure(&p)
        return p
    }

    func render(_ p: MXParams, input: Buffers, frames: Int, outLayout: [Int] = [2], times: Int = 1) -> Buffers {
        var p = p
        MXEngineSetParams(engine, &p)
        var out = Buffers(frames: frames, layout: outLayout)
        for _ in 0..<times {
            out = Buffers(frames: frames, layout: outLayout)
            MXEngineRender(engine, input.list.unsafePointer, out.list.unsafeMutablePointer)
        }
        return out
    }

    func testUnityPassThrough() {
        let input = Buffers(frames: 256, layout: [2]) { _, f, c in c == 0 ? sin(Float(f) * 0.1) * 0.5 : cos(Float(f) * 0.1) * 0.5 }
        let out = render(params(), input: input, frames: 256)
        for f in stride(from: 0, to: 256, by: 17) {
            XCTAssertEqual(out.sample(0, f, 0), input.sample(0, f, 0), accuracy: 1e-6)
            XCTAssertEqual(out.sample(0, f, 1), input.sample(0, f, 1), accuracy: 1e-6)
        }
    }

    func testSourceGainAfterRamp() {
        let input = Buffers(frames: 128, layout: [2]) { _, _, _ in 0.4 }
        let p = params { $0.setSourceGain(0, 0.5) }
        let out = render(p, input: input, frames: 128, times: 2)   // first cycle ramps 1 → 0.5
        XCTAssertEqual(out.sample(0, 64, 0), 0.2, accuracy: 1e-5)
        XCTAssertEqual(out.sample(0, 64, 1), 0.2, accuracy: 1e-5)
    }

    func testMuteSilencesApp() {
        let input = Buffers(frames: 128, layout: [2]) { _, _, _ in 0.7 }
        let out = render(params { $0.setSourceGain(0, 0) }, input: input, frames: 128, times: 2)
        XCTAssertEqual(out.sample(0, 100, 0), 0, accuracy: 1e-7)
    }

    func testTwoSourcesAreMixed() {
        let input = Buffers(frames: 64, layout: [2, 2]) { b, _, _ in b == 0 ? 0.1 : 0.25 }
        let out = render(params(sources: [1, 1]), input: input, frames: 64)
        XCTAssertEqual(out.sample(0, 10, 0), 0.35, accuracy: 1e-6)
    }

    func testTapsAreTakenFromTheEndOfTheInputList() {
        // Buffer 0 is a sub-device input (e.g. a headset microphone) and must be ignored.
        let input = Buffers(frames: 64, layout: [1, 2]) { b, _, _ in b == 0 ? 0.9 : 0.2 }
        let out = render(params(), input: input, frames: 64)
        XCTAssertEqual(out.sample(0, 5, 0), 0.2, accuracy: 1e-6)
    }

    func testNonInterleavedSource() {
        let input = Buffers(frames: 64, layout: [1, 1]) { b, _, _ in b == 0 ? 0.3 : -0.3 }
        let out = render(params(sources: [2]), input: input, frames: 64)
        XCTAssertEqual(out.sample(0, 3, 0), 0.3, accuracy: 1e-6)
        XCTAssertEqual(out.sample(0, 3, 1), -0.3, accuracy: 1e-6)
    }

    func testMissingTapStreamsGiveSilence() {
        let input = Buffers(frames: 64, layout: [2]) { _, _, _ in 0.5 }
        let out = render(params(sources: [1, 1, 1]), input: input, frames: 64)
        XCTAssertEqual(out.sample(0, 3, 0), 0)
    }

    func testBoostIsLimitedBelowFullScale() {
        let input = Buffers(frames: 512, layout: [2]) { _, f, _ in sin(Float(f) * 0.05) * 0.9 }
        let out = render(params { $0.masterGain = 2 }, input: input, frames: 512, times: 3)
        let peak = (0..<512).map { abs(out.sample(0, $0, 0)) }.max()!
        XCTAssertLessThanOrEqual(peak, 0.9662)
        XCTAssertGreaterThan(peak, 0.9)            // loud, but not clipped
    }

    func testBoostDoublesQuietSignal() {
        let input = Buffers(frames: 256, layout: [2]) { _, _, _ in 0.1 }
        let out = render(params { $0.masterGain = 2 }, input: input, frames: 256, times: 2)
        XCTAssertEqual(out.sample(0, 200, 0), 0.2, accuracy: 1e-5)
    }

    func testBalanceFullRight() {
        let input = Buffers(frames: 64, layout: [2]) { _, _, _ in 0.5 }
        let out = render(params { $0.balance = 1 }, input: input, frames: 64)
        XCTAssertEqual(out.sample(0, 10, 0), 0, accuracy: 1e-7)
        XCTAssertEqual(out.sample(0, 10, 1), 0.5, accuracy: 1e-6)
    }

    func testMonoSumsChannels() {
        let input = Buffers(frames: 64, layout: [2]) { _, _, c in c == 0 ? 0.4 : 0 }
        let out = render(params { $0.mono = true }, input: input, frames: 64)
        XCTAssertEqual(out.sample(0, 10, 0), 0.2, accuracy: 1e-6)
        XCTAssertEqual(out.sample(0, 10, 1), 0.2, accuracy: 1e-6)
    }

    func testMonoOutputDevice() {
        let input = Buffers(frames: 64, layout: [2]) { _, _, c in c == 0 ? 0.4 : 0.2 }
        let out = render(params(), input: input, frames: 64, outLayout: [1])
        XCTAssertEqual(out.sample(0, 10, 0), 0.3, accuracy: 1e-6)
    }

    func testExtraOutputChannelsAreSilent() {
        let input = Buffers(frames: 64, layout: [2]) { _, _, _ in 0.4 }
        let out = render(params(), input: input, frames: 64, outLayout: [6])
        XCTAssertEqual(out.sample(0, 10, 1), 0.4, accuracy: 1e-6)
        XCTAssertEqual(out.sample(0, 10, 4), 0)
    }

    func testLargeBuffersAreProcessedInChunks() {
        let input = Buffers(frames: 4096, layout: [2]) { _, f, _ in Float(f % 100) / 1000 }
        let out = render(params(), input: input, frames: 4096)
        XCTAssertEqual(out.sample(0, 3999, 0), input.sample(0, 3999, 0), accuracy: 1e-6)
    }

    // MARK: Equaliser

    func testResponseOfToneControls() {
        var p = params { $0.eqEnabled = true; $0.bassDB = 6; $0.trebleDB = -6 }
        XCTAssertEqual(MXEqualizerResponseDB(&p, rate, 25), 6, accuracy: 0.5)
        XCTAssertEqual(MXEqualizerResponseDB(&p, rate, 1000), 0, accuracy: 1)
        XCTAssertEqual(MXEqualizerResponseDB(&p, rate, 20000), -6, accuracy: 0.5)
    }

    func testGraphicBandPeaksAtItsFrequency() {
        for band in 0..<Int(MX_GRAPHIC_BANDS) {
            var p = params { p in
                p.eqEnabled = true
                withUnsafeMutableBytes(of: &p.bandDB) { $0.bindMemory(to: Float.self)[band] = 9 }
            }
            let f = Double(MXGraphicBandFrequency(Int32(band)))
            XCTAssertEqual(MXEqualizerResponseDB(&p, rate, f), 9, accuracy: 0.05, "band \(band)")
        }
    }

    func testDisabledEqualizerIsFlat() {
        var p = params { $0.eqEnabled = false; $0.bassDB = 12 }
        XCTAssertEqual(MXEqualizerResponseDB(&p, rate, 50), 0)
    }

    func testRenderedSineMatchesPredictedResponse() {
        let frequency: Float = 1000
        let frames = 4800
        let sr = Float(rate)
        let input = Buffers(frames: frames, layout: [2]) { _, f, _ in sin(2 * .pi * frequency * Float(f) / sr) * 0.1 }
        var p = params { p in
            p.eqEnabled = true
            p.limiter = false
            withUnsafeMutableBytes(of: &p.bandDB) { $0.bindMemory(to: Float.self)[5] = 6 }   // 1 kHz band
        }
        let out = render(p, input: input, frames: frames, times: 3)
        let peak = (frames / 2..<frames).map { abs(out.sample(0, $0, 0)) }.max()!
        let measured = 20 * log10(Double(peak) / 0.1)
        XCTAssertEqual(measured, MXEqualizerResponseDB(&p, rate, 1000), accuracy: 0.2)
    }

    func testPeakMeterReportsLevels() {
        let input = Buffers(frames: 256, layout: [2]) { _, _, _ in 0.5 }
        _ = render(params(), input: input, frames: 256)
        XCTAssertEqual(MXEngineReadPeak(engine, 0), 0.5, accuracy: 0.01)
        XCTAssertEqual(MXEngineReadPeak(engine, -1), 0.5, accuracy: 0.01)
    }

    // MARK: Performance (battery): full chain on a typical 512-frame cycle

    func testRenderCostWithEveryEffectOn() {
        let input = Buffers(frames: 512, layout: [2, 2, 2, 2]) { _, f, _ in sin(Float(f) * 0.03) * 0.3 }
        var p = params(sources: [1, 1, 1, 1]) { p in
            p.eqEnabled = true; p.bassDB = 4; p.midDB = -2; p.trebleDB = 3; p.preampDB = -3
            withUnsafeMutableBytes(of: &p.bandDB) { raw in for i in 0..<10 { raw.bindMemory(to: Float.self)[i] = Float(i % 3) - 1 } }
            p.width = 1.4; p.balance = 0.1; p.masterGain = 1.8
        }
        MXEngineSetParams(engine, &p)
        let out = Buffers(frames: 512, layout: [2])
        let cycles = 2000
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<cycles { MXEngineRender(engine, input.list.unsafePointer, out.list.unsafeMutablePointer) }
        let perCycle = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(cycles)
        let budget = 512 / rate * 1e9          // real time available for one cycle
        print("DSP: \(Int(perCycle / 1000)) µs per 512-frame cycle, \(String(format: "%.2f", perCycle / budget * 100)) % of real time")
        XCTAssertLessThan(perCycle / budget, 0.05)   // under 5 % of one core even in Debug
    }
}
