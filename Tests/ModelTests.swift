import XCTest
import os
@testable import Mixer

final class VolumeMathTests: XCTestCase {
    func testLimitDependsOnLock() {
        XCTAssertEqual(VolumeMath.limit(boostUnlocked: false), 1)
        XCTAssertEqual(VolumeMath.limit(boostUnlocked: true), 2)
        XCTAssertEqual(VolumeMath.clamp(1.7, boostUnlocked: false), 1)
        XCTAssertEqual(VolumeMath.clamp(1.7, boostUnlocked: true), 1.7)
        XCTAssertEqual(VolumeMath.clamp(3, boostUnlocked: true), 2)
        XCTAssertEqual(VolumeMath.clamp(-1, boostUnlocked: true), 0)
    }

    func testLevelsShownAsZeroAreZero() {
        XCTAssertEqual(VolumeMath.clamp(0.004, boostUnlocked: false), 0)
        XCTAssertEqual(VolumeMath.clamp(0.01, boostUnlocked: false), 0.01)
    }

    func testMasterSplit() {
        XCTAssertTrue(VolumeMath.split(master: 0.4, deviceHasVolume: true) == (0.4, 1))
        XCTAssertTrue(VolumeMath.split(master: 1.5, deviceHasVolume: true) == (1, 1.5))
        XCTAssertTrue(VolumeMath.split(master: 0.4, deviceHasVolume: false) == (1, 0.4))
    }

    func testExternalVolumeChange() {
        XCTAssertEqual(VolumeMath.masterAfterExternalChange(hardware: 1, currentMaster: 1.6), 1.6)   // boost kept
        XCTAssertEqual(VolumeMath.masterAfterExternalChange(hardware: 0.8, currentMaster: 1.6), 0.8) // volume key down
        XCTAssertEqual(VolumeMath.masterAfterExternalChange(hardware: 0.3, currentMaster: 0.5), 0.3)
    }

    func testMeterScale() {
        XCTAssertEqual(VolumeMath.meterFraction(0), 0)
        XCTAssertEqual(VolumeMath.meterFraction(1), 1)
        XCTAssertEqual(VolumeMath.meterFraction(2), 1)
        XCTAssertEqual(VolumeMath.meterFraction(0.0562), 0.5, accuracy: 0.01)   // -25 dB
        XCTAssertEqual(VolumeMath.meterFraction(0.0001), 0)
    }

    func testEqualizerValueLabel() {
        XCTAssertEqual(Format.gain(0), "0")
        XCTAssertFalse(Format.gain(-12).contains("dB"))
        XCTAssertTrue(Format.gain(6).hasPrefix("+6"))
    }

    func testSliderHoldsAt100() {
        XCTAssertEqual(VolumeMath.snapToUnity(1.02, limit: 2), 1)
        XCTAssertEqual(VolumeMath.snapToUnity(0.98, limit: 2), 1)
        XCTAssertEqual(VolumeMath.snapToUnity(0.98, limit: 1), 0.98)
        XCTAssertEqual(VolumeMath.snapToUnity(0.995, limit: 1), 1)
        XCTAssertEqual(VolumeMath.snapToUnity(0.5, limit: 2), 0.5)
    }

    func testPercentFormatting() {
        XCTAssertEqual(VolumeMath.percent(1.5), "150 %")
        XCTAssertEqual(VolumeMath.percent(0.004), "0 %")
    }
}

final class DeviceEffectsTests: XCTestCase {
    func testDefaultIsNeutral() {
        XCTAssertTrue(DeviceEffects().isNeutral)
        var fx = DeviceEffects()
        fx.bassDB = 6                    // EQ off: still neutral
        XCTAssertTrue(fx.isNeutral)
        fx.eqEnabled = true
        XCTAssertFalse(fx.isNeutral)
        var mono = DeviceEffects(); mono.mono = true
        XCTAssertFalse(mono.isNeutral)
    }

    func testPresetsEnableEqualizerAndHaveTenBands() {
        for preset in EQPreset.allCases {
            XCTAssertEqual(preset.values.bands.count, DeviceEffects.bandCount, preset.title)
            XCTAssertTrue(preset.values.bands.allSatisfy { DeviceEffects.toneRange.contains($0) })
        }
        var fx = DeviceEffects()
        fx.apply(.bassBoost)
        XCTAssertTrue(fx.eqEnabled)
        XCTAssertEqual(fx.preset, .bassBoost)
        XCTAssertGreaterThan(fx.responseDB(at: 40), 3)
        fx.apply(.flat)
        XCTAssertEqual(fx.responseDB(at: 40), 0, accuracy: 0.01)
    }

    func testPresetsDoNotClipAtFullScale() {
        // Positive boosts are compensated by the preamp so the peak gain stays small.
        for preset in EQPreset.allCases where preset != .flat && preset != .custom {
            var fx = DeviceEffects(); fx.apply(preset)
            let maxGain = (0...300).map { fx.responseDB(at: 20 * pow(1000, Double($0) / 300)) }.max()!
            XCTAssertLessThan(maxGain, 6, preset.title)
        }
    }

    func testCodableRoundTripAndTolerantDecoding() throws {
        var fx = DeviceEffects()
        fx.apply(.vocal); fx.balance = -0.3; fx.width = 1.5
        let decoded = try JSONDecoder().decode(DeviceEffects.self, from: JSONEncoder().encode(fx))
        XCTAssertEqual(decoded, fx)

        let old = Data(#"{"eqEnabled":true,"bandsDB":[1,2,3],"preset":"unknown"}"#.utf8)
        let migrated = try JSONDecoder().decode(DeviceEffects.self, from: old)
        XCTAssertEqual(migrated.bandsDB.count, DeviceEffects.bandCount)
        XCTAssertEqual(migrated.bandsDB[2], 3)
        XCTAssertEqual(migrated.preset, .custom)
        XCTAssertTrue(migrated.limiter)
    }

    func testWriteIntoParams() {
        var fx = DeviceEffects(); fx.apply(.loudness); fx.mono = true
        var p = MXParams(); MXParamsInitDefault(&p)
        fx.write(into: &p)
        XCTAssertTrue(p.eqEnabled)
        XCTAssertEqual(p.bassDB, fx.bassDB)
        XCTAssertEqual(p.width, 0)
        XCTAssertEqual(p.bandDB.9, fx.bandsDB[9])
    }
}

@MainActor
final class MixerStoreTests: XCTestCase {
    private func makeStore() -> (MixerStore, UserDefaults) {
        let name = "MixerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (MixerStore(defaults: defaults, startMonitoring: false), defaults)
    }

    func testAppVolumeIsPersistedAndUnityIsRemoved() {
        let (store, defaults) = makeStore()
        store.setUnlocked(true, .app("com.example.player"))
        store.setVolume(1.5, for: "com.example.player")
        XCTAssertEqual(store.volume(for: "com.example.player"), 1.5)
        store.saveNow()
        let reloaded = MixerStore(defaults: defaults, startMonitoring: false)
        XCTAssertEqual(reloaded.volume(for: "com.example.player"), 1.5)
        store.setVolume(1.0, for: "com.example.player")
        XCTAssertNil(store.appVolumes["com.example.player"])
    }

    func testEachAppHasItsOwnLock() {
        let (store, defaults) = makeStore()
        store.setUnlocked(true, .app("a"))
        store.setVolume(1.8, for: "a")
        store.setVolume(1.8, for: "b")
        XCTAssertEqual(store.volume(for: "a"), 1.8)
        XCTAssertEqual(store.volume(for: "b"), 1)                 // still locked
        XCTAssertFalse(store.isUnlocked(.output("a")))            // same name, different kind
        store.saveNow()
        XCTAssertTrue(MixerStore(defaults: defaults, startMonitoring: false).isUnlocked(.app("a")))

        store.setUnlocked(true, .app("b"))
        store.setVolume(1.4, for: "b")
        store.setUnlocked(false, .app("a"))
        XCTAssertEqual(store.volume(for: "a"), 1)
        XCTAssertEqual(store.volume(for: "b"), 1.4)               // untouched by the other lock
    }

    func testOutputLocksAreIndependentAndDropSavedBoost() {
        let (_, defaults) = makeStore()
        defaults.set(["speakers": 1.6, "phones": 1.3, "hdmi": 0.4], forKey: "outputLevels")
        defaults.set(["output:speakers", "output:phones"], forKey: "unlockedItems")
        let store = MixerStore(defaults: defaults, startMonitoring: false)
        XCTAssertEqual(store.limit(.output("speakers")), 2)
        XCTAssertEqual(store.limit(.output("hdmi")), 1)
        store.setUnlocked(false, .output("speakers"))
        store.setUnlocked(false, .output("hdmi"))
        XCTAssertEqual(store.outputLevels, ["phones": 1.3, "hdmi": 0.4])
    }

    func testMasterStopsAt100WithoutUnlockedOutput() {
        let (store, _) = makeStore()
        store.setMaster(1.6)
        XCTAssertEqual(store.master, 1)
    }

    func testMuteGivesZeroGain() {
        let (store, _) = makeStore()
        store.setVolume(0.7, for: "x")
        store.setMuted(true, for: "x")
        XCTAssertEqual(store.effectiveGain(for: "x"), 0)
        store.resetApp("x")
        XCTAssertEqual(store.effectiveGain(for: "x"), 1)
    }

    func testNoRoutingWithoutOutputDevice() {
        let (store, _) = makeStore()
        store.setVolume(0.5, for: "x")
        XCTAssertNil(store.desiredPlan())
        XCTAssertFalse(store.isRouting)
    }
}

final class HardwareWriterTests: XCTestCase {
    /// A slow device receives only the newest value, never the queue of all the intermediate ones.
    func testKeepsOnlyTheNewestValue() {
        let writer = HardwareWriter()
        let written = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let start = Date()
        for i in 0..<200 {
            writer.submit("volume") { Thread.sleep(forTimeInterval: 0.05); written.withLock { $0.append(i) } }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.04)      // the caller never waits
        writer.flush()
        let values = written.withLock { $0 }
        XCTAssertEqual(values.last, 199)
        XCTAssertLessThan(values.count, 5)
    }

    func testControlsAreIndependent() {
        let writer = HardwareWriter()
        let written = OSAllocatedUnfairLock<Set<String>>(initialState: [])
        for name in ["a", "b", "c"] { writer.submit(name) { _ = written.withLock { $0.insert(name) } } }
        writer.flush()
        XCTAssertEqual(written.withLock { $0 }, ["a", "b", "c"])
    }
}

final class EqualizerCurveTests: XCTestCase {
    func testBatchResponseMatchesSingle() {
        var fx = DeviceEffects(); fx.apply(.loudness)
        let frequencies = [25.0, 100, 1000, 9000, 18000]
        for (f, dB) in zip(frequencies, fx.responseDB(at: frequencies)) { XCTAssertEqual(dB, fx.responseDB(at: f), accuracy: 1e-9) }
        XCTAssertEqual(DeviceEffects().responseDB(at: frequencies), [0, 0, 0, 0, 0])
    }
}
