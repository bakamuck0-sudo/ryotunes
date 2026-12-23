import Accelerate
import AVFoundation
import XCTest
@testable import Ryotunes

final class EqualizerTests: XCTestCase {

    // MARK: - Helpers

    private func makeStore() throws -> SettingsStore {
        let db = try AppDatabase.inMemory()
        return SettingsStore(db: db)
    }

    private func decodeEnvelope(_ raw: String) throws -> [String: Any] {
        let data = try XCTUnwrap(raw.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func activeObject(_ store: SettingsStore) throws -> [String: Any] {
        let raw = try XCTUnwrap(store.string("equalizer_json"))
        let envelope = try decodeEnvelope(raw)
        XCTAssertEqual((envelope["version"] as? NSNumber)?.intValue, 1)
        return try XCTUnwrap(envelope["active"] as? [String: Any])
    }

    private func doubleValue(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private func writeEqualizerTestWAV(to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frameCount = AVAudioFrameCount(4410)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw NSError(
                domain: "EqualizerTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Could not allocate audio buffer"]
            )
        }
        buffer.frameLength = frameCount
        if let channels = buffer.floatChannelData {
            for channel in 0..<Int(format.channelCount) {
                let samples = channels[channel]
                for frame in 0..<Int(frameCount) {
                    let phase = Float(frame) * 2 * Float.pi * 440 / 44100
                    samples[frame] = sinf(phase) * 0.1
                }
            }
        }
        try file.write(from: buffer)
    }

    // MARK: - Model defaults and normalization

    func testFlatMatchesGoDefault() {
        let flat = EqualizerSettings.flat
        XCTAssertFalse(flat.enabled)
        XCTAssertEqual(flat.preamp, 0)
        XCTAssertEqual(flat.preset, "Flat")
        XCTAssertEqual(flat.bands.count, 5)

        let expectedTypes: [EQBandType] = [.lowShelf, .peak, .peak, .peak, .highShelf]
        let expectedFrequencies: [Double] = [60, 250, 1000, 4000, 12000]
        let expectedQ: [Double] = [0.707, 1, 1, 1, 0.707]
        for (index, band) in flat.bands.enumerated() {
            XCTAssertEqual(band.type, expectedTypes[index])
            XCTAssertEqual(band.frequency, expectedFrequencies[index])
            XCTAssertEqual(band.gain, 0)
            XCTAssertEqual(band.q, expectedQ[index], accuracy: 1e-9)
            XCTAssertTrue(band.enabled)
        }

        XCTAssertEqual(flat.normalized(), flat)
    }

    func testNormalizeClampsAndFallbacks() {
        let settings = EqualizerSettings(
            enabled: true,
            preamp: .nan,
            preset: "  Rock  ",
            bands: [
                EQBand(type: .peak, frequency: 5, gain: -99, q: 0.01, enabled: false),
                EQBand(type: .highShelf, frequency: 50000, gain: 99, q: 100, enabled: true),
                EQBand(type: .peak, frequency: .nan, gain: .infinity, q: -.infinity, enabled: true),
                EQBand(type: .peak, frequency: 1000, gain: .nan, q: .nan, enabled: true),
                EQBand(type: .lowPass, frequency: 100, gain: 50, q: 1, enabled: true)
            ]
        )
        let normalized = settings.normalized()
        XCTAssertTrue(normalized.enabled)
        XCTAssertEqual(normalized.preamp, 0)
        XCTAssertEqual(normalized.preset, "Rock")
        XCTAssertEqual(normalized.bands.count, 5)

        let first = normalized.bands[0]
        XCTAssertEqual(first.type, .peak)
        XCTAssertEqual(first.frequency, 20)
        XCTAssertEqual(first.gain, -12)
        XCTAssertEqual(first.q, 0.1)
        XCTAssertFalse(first.enabled)

        let second = normalized.bands[1]
        XCTAssertEqual(second.type, .highShelf)
        XCTAssertEqual(second.frequency, 20000)
        XCTAssertEqual(second.gain, 12)
        XCTAssertEqual(second.q, 18)
        XCTAssertTrue(second.enabled)

        let third = normalized.bands[2]
        XCTAssertEqual(third.type, .peak)
        XCTAssertEqual(third.frequency, 1000)
        XCTAssertEqual(third.gain, 0)
        XCTAssertEqual(third.q, 1)
        XCTAssertTrue(third.enabled)

        let fourth = normalized.bands[3]
        XCTAssertEqual(fourth.frequency, 1000)
        XCTAssertEqual(fourth.gain, 0)
        XCTAssertEqual(fourth.q, 1)

        let fifth = normalized.bands[4]
        XCTAssertEqual(fifth.type, .lowPass)
        XCTAssertEqual(fifth.frequency, 100)
        XCTAssertEqual(fifth.gain, 12)
        XCTAssertEqual(fifth.q, 1)

        var preampSettings = EqualizerSettings.flat
        preampSettings.preamp = -100
        XCTAssertEqual(preampSettings.normalized().preamp, -24)
        preampSettings.preamp = 100
        XCTAssertEqual(preampSettings.normalized().preamp, 12)
        preampSettings.preamp = .infinity
        XCTAssertEqual(preampSettings.normalized().preamp, 0)
        preampSettings.preamp = -.infinity
        XCTAssertEqual(preampSettings.normalized().preamp, 0)
    }

    func testNormalizeTruncatesBandsAndTrimsPreset() {
        let bands = (0..<25).map { index in
            EQBand(
                type: .peak,
                frequency: Double(100 + index * 10),
                gain: 1,
                q: 1,
                enabled: true
            )
        }
        let settings = EqualizerSettings(
            enabled: false,
            preamp: 0,
            preset: "\n  Bass boost \t",
            bands: bands
        )
        let normalized = settings.normalized()
        XCTAssertEqual(normalized.preset, "Bass boost")
        XCTAssertEqual(normalized.bands.count, 20)
        for index in 0..<20 {
            XCTAssertEqual(normalized.bands[index].frequency, Double(100 + index * 10))
        }
    }

    func testUnknownBandTypeDecodesAsPeak() throws {
        let json = "{\"type\":\"comb\",\"frequency\":100,\"gain\":2,\"q\":1.5,\"enabled\":true}"
        let band = try JSONDecoder().decode(EQBand.self, from: Data(json.utf8))
        XCTAssertEqual(band.type, .peak)
        XCTAssertEqual(band.frequency, 100)
        XCTAssertEqual(band.gain, 2)
        XCTAssertEqual(band.q, 1.5)
        XCTAssertTrue(band.enabled)

        let sparse = try JSONDecoder().decode(EQBand.self, from: Data("{\"type\":\"peak\"}".utf8))
        XCTAssertEqual(sparse.frequency, 0)
        XCTAssertEqual(sparse.gain, 0)
        XCTAssertEqual(sparse.q, 0)
        XCTAssertFalse(sparse.enabled)
        let normalized = EqualizerSettings(
            enabled: false,
            preamp: 0,
            preset: "",
            bands: [sparse]
        ).normalized()
        XCTAssertEqual(normalized.bands[0].frequency, 20)
        XCTAssertEqual(normalized.bands[0].q, 0.1)
    }

    // MARK: - Built-in presets

    func testBuiltInPresetsMatchGoTable() {
        let expected: [(name: String, preamp: Double, bands: [(EQBandType, Double, Double, Double)])] = [
            ("Flat", 0.0, [
                (.lowShelf, 60, 0, 0.707), (.peak, 250, 0, 1),
                (.peak, 1000, 0, 1), (.peak, 4000, 0, 1),
                (.highShelf, 12000, 0, 0.707)
            ]),
            ("Bass boost", -5.998233, [
                (.lowShelf, 60, 6, 0.707), (.peak, 150, 4, 1),
                (.peak, 400, 1, 1), (.peak, 1000, 0, 1),
                (.highShelf, 12000, 0, 0.707)
            ]),
            ("Bass reducer", 0.0, [
                (.lowShelf, 60, -6, 0.707), (.peak, 150, -4, 1),
                (.peak, 400, -1, 1), (.peak, 1000, 0, 1),
                (.highShelf, 12000, 0, 0.707)
            ]),
            ("Treble boost", -6.421109, [
                (.lowShelf, 60, 0, 0.707), (.peak, 1000, 0, 1),
                (.peak, 4000, 3, 1), (.peak, 8000, 5, 1),
                (.highShelf, 12000, 6, 0.707)
            ]),
            ("Vocal", -4.503184, [
                (.lowShelf, 80, -2, 0.707), (.peak, 250, 1, 1),
                (.peak, 1500, 4, 1.2), (.peak, 4000, 3, 1),
                (.highShelf, 12000, 1, 0.707)
            ]),
            ("Loudness", -4.983077, [
                (.lowShelf, 60, 5, 0.707), (.peak, 400, 2, 1),
                (.peak, 1000, -1, 1), (.peak, 4000, 2, 1),
                (.highShelf, 12000, 5, 0.707)
            ]),
            ("V-shape", -4.993420, [
                (.lowShelf, 70, 5, 0.707), (.peak, 250, 2, 1),
                (.peak, 1000, -3, 1), (.peak, 4000, 2, 1),
                (.highShelf, 11000, 5, 0.707)
            ]),
            ("Acoustic", -2.124966, [
                (.lowShelf, 80, 2, 0.707), (.peak, 300, -1, 1),
                (.peak, 1200, 2, 1), (.peak, 5000, 2, 1),
                (.highShelf, 12000, 1, 0.707)
            ]),
            ("Electronic", -4.190226, [
                (.lowShelf, 60, 4, 0.707), (.peak, 500, -1, 1),
                (.peak, 2000, 2, 1), (.peak, 7000, 4, 1),
                (.highShelf, 14000, 2, 0.707)
            ]),
            ("Speech", -4.330349, [
                (.highPass, 70, 0, 0.707), (.peak, 180, -3, 1),
                (.peak, 1200, 4, 1), (.peak, 3500, 3, 1),
                (.lowPass, 14000, 0, 0.707)
            ])
        ]

        let presets = EqualizerSettings.builtInPresets
        XCTAssertEqual(presets.count, 10)
        XCTAssertEqual(presets.map { $0.name }, expected.map { $0.name })

        for (index, preset) in presets.enumerated() {
            let reference = expected[index]
            XCTAssertEqual(preset.name, reference.name)
            XCTAssertEqual(preset.preamp, reference.preamp, accuracy: 0.01, "preamp \(preset.name)")
            XCTAssertEqual(
                preset.preamp,
                EqualizerDSP.curveHeadroom(bands: preset.bands),
                accuracy: 1e-9,
                "computed headroom \(preset.name)"
            )
            XCTAssertEqual(preset.bands.count, reference.bands.count, preset.name)
            for (bandIndex, band) in preset.bands.enumerated() {
                let tuple = reference.bands[bandIndex]
                XCTAssertEqual(band.type, tuple.0, "\(preset.name) band \(bandIndex) type")
                XCTAssertEqual(band.frequency, tuple.1, "\(preset.name) band \(bandIndex) frequency")
                XCTAssertEqual(band.gain, tuple.2, "\(preset.name) band \(bandIndex) gain")
                XCTAssertEqual(band.q, tuple.3, accuracy: 1e-9, "\(preset.name) band \(bandIndex) q")
                XCTAssertTrue(band.enabled)
            }
        }
    }

    func testApplyPresetCaseInsensitiveAndUnknown() {
        var settings = EqualizerSettings.flat
        settings.enabled = true
        XCTAssertTrue(settings.applyPreset(named: "bass BOOST"))
        XCTAssertEqual(settings.preset, "Bass boost")
        XCTAssertEqual(settings.preamp, EqualizerSettings.builtInPresets[1].preamp)
        XCTAssertEqual(settings.bands, EqualizerSettings.builtInPresets[1].bands)
        XCTAssertTrue(settings.enabled)

        let before = settings
        XCTAssertFalse(settings.applyPreset(named: "Nonexistent"))
        XCTAssertEqual(settings, before)

        var disabled = EqualizerSettings.flat
        disabled.apply(EqualizerSettings.builtInPresets[2])
        XCTAssertFalse(disabled.enabled)
        XCTAssertEqual(disabled.preset, "Bass reducer")
        XCTAssertEqual(disabled.preamp, 0)
    }

    // MARK: - JSON

    func testSettingsJSONRoundTripAndOmitEmptyPreset() throws {
        let original = EqualizerSettings(
            enabled: true,
            preamp: -3.5,
            preset: "Vocal",
            bands: [
                EQBand(type: .lowShelf, frequency: 80, gain: -2, q: 0.707, enabled: true),
                EQBand(type: .bandPass, frequency: 1500, gain: 4, q: 1.2, enabled: false),
                EQBand(type: .notch, frequency: 1000, gain: 0, q: 4, enabled: true)
            ]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(EqualizerSettings.self, from: data)
        XCTAssertEqual(decoded, original)

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["enabled"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(doubleValue(object["preamp"])), -3.5)
        XCTAssertEqual(object["preset"] as? String, "Vocal")
        let bands = try XCTUnwrap(object["bands"] as? [[String: Any]])
        XCTAssertEqual(bands.count, 3)
        XCTAssertEqual(bands[0]["type"] as? String, "lowshelf")
        XCTAssertEqual(bands[1]["type"] as? String, "bandpass")
        XCTAssertEqual(bands[2]["type"] as? String, "notch")
        XCTAssertEqual(try XCTUnwrap(doubleValue(bands[0]["frequency"])), 80)
        XCTAssertEqual(try XCTUnwrap(doubleValue(bands[0]["gain"])), -2)
        XCTAssertEqual(try XCTUnwrap(doubleValue(bands[0]["q"])), 0.707, accuracy: 1e-12)
        XCTAssertEqual(bands[0]["enabled"] as? Bool, true)
        XCTAssertEqual(bands[1]["enabled"] as? Bool, false)

        var noPreset = original
        noPreset.preset = ""
        let noPresetData = try JSONEncoder().encode(noPreset)
        let noPresetObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: noPresetData) as? [String: Any]
        )
        XCTAssertNil(noPresetObject["preset"])
        XCTAssertEqual(try JSONDecoder().decode(EqualizerSettings.self, from: noPresetData).preset, "")

        let missingPreset = try JSONDecoder().decode(
            EqualizerSettings.self,
            from: Data("{\"enabled\":true,\"preamp\":0,\"bands\":[]}".utf8)
        )
        XCTAssertTrue(missingPreset.enabled)
        XCTAssertEqual(missingPreset.preset, "")
        XCTAssertTrue(missingPreset.bands.isEmpty)
    }

    func testStorageDecodeRejectsInvalidData() throws {
        XCTAssertNil(EqualizerStorage.decode(nil))
        XCTAssertNil(EqualizerStorage.decode(""))
        XCTAssertNil(EqualizerStorage.decode("not json"))
        XCTAssertNil(EqualizerStorage.decode("{}"))
        XCTAssertNil(
            EqualizerStorage.decode(
                "{\"version\":2,\"active\":{\"enabled\":true,\"preamp\":0,\"bands\":[]}}"
            )
        )
        XCTAssertNil(EqualizerStorage.decode("{\"version\":1,\"active\":\"bad\"}"))

        let valid = """
        {"version":1,"active":{"enabled":true,"preamp":3,"preset":"  Mine ","bands":[{"type":"peak","frequency":5,"gain":20,"q":0,"enabled":true}]}}
        """
        let decoded = try XCTUnwrap(EqualizerStorage.decode(valid))
        XCTAssertTrue(decoded.enabled)
        XCTAssertEqual(decoded.preamp, 3)
        XCTAssertEqual(decoded.preset, "Mine")
        XCTAssertEqual(decoded.bands.count, 1)
        XCTAssertEqual(decoded.bands[0].frequency, 20)
        XCTAssertEqual(decoded.bands[0].gain, 12)
        XCTAssertEqual(decoded.bands[0].q, 0.1)
    }

    // MARK: - Controller persistence

    @MainActor
    func testControllerMissingCorruptAndUnknownVersionStayFlatAndUntouched() async throws {
        let store = try makeStore()
        XCTAssertNil(store.string("equalizer_json"))

        let missing = EqualizerController(settings: store)
        XCTAssertEqual(missing.settings, .flat)
        XCTAssertNil(store.string("equalizer_json"))

        let corruptRaw = "{not valid json"
        try store.set(corruptRaw, for: "equalizer_json")
        let corrupt = EqualizerController(settings: store)
        XCTAssertEqual(corrupt.settings, .flat)
        XCTAssertEqual(store.string("equalizer_json"), corruptRaw)

        let unknownVersionRaw = """
        {"version":2,"active":{"enabled":true,"preamp":6,"preset":"Flat","bands":[]}}
        """
        try store.set(unknownVersionRaw, for: "equalizer_json")
        let unknown = EqualizerController(settings: store)
        XCTAssertEqual(unknown.settings, .flat)
        XCTAssertEqual(store.string("equalizer_json"), unknownVersionRaw)

        let invalidShapeRaw = "{\"version\":1,\"active\":{\"enabled\":\"yes\"}}"
        try store.set(invalidShapeRaw, for: "equalizer_json")
        let invalid = EqualizerController(settings: store)
        XCTAssertEqual(invalid.settings, .flat)
        XCTAssertEqual(store.string("equalizer_json"), invalidShapeRaw)

        // The next user edit overwrites the unreadable value with valid JSON.
        corrupt.setEnabled(true)
        XCTAssertNotEqual(store.string("equalizer_json"), corruptRaw)
        let active = try activeObject(store)
        XCTAssertEqual(active["enabled"] as? Bool, true)
        XCTAssertEqual(active["preset"] as? String, "Flat")
    }

    @MainActor
    func testControllerLoadsValidStateNormalizedWithoutRewriting() async throws {
        let store = try makeStore()
        let raw = """
        {"version":1,"active":{"enabled":true,"preamp":99,"preset":"  My Curve  ","bands":[{"type":"peak","frequency":5,"gain":50,"q":0,"enabled":true},{"type":"bogus","frequency":1000,"gain":0,"q":1,"enabled":false}]}}
        """
        try store.set(raw, for: "equalizer_json")
        let controller = EqualizerController(settings: store)
        XCTAssertTrue(controller.settings.enabled)
        XCTAssertEqual(controller.settings.preamp, 12)
        XCTAssertEqual(controller.settings.preset, "My Curve")
        XCTAssertEqual(controller.settings.bands.count, 2)
        XCTAssertEqual(controller.settings.bands[0].frequency, 20)
        XCTAssertEqual(controller.settings.bands[0].gain, 12)
        XCTAssertEqual(controller.settings.bands[0].q, 0.1)
        XCTAssertEqual(controller.settings.bands[1].type, .peak)
        XCTAssertFalse(controller.settings.bands[1].enabled)
        XCTAssertEqual(store.string("equalizer_json"), raw)
    }

    @MainActor
    func testControllerPersistenceAndLiveSnapshot() async throws {
        let store = try makeStore()
        let controller = EqualizerController(settings: store)
        XCTAssertEqual(controller.settings, .flat)
        let initialGeneration = controller.currentSnapshot.generation
        XCTAssertFalse(controller.currentSnapshot.settings.enabled)
        XCTAssertEqual(controller.currentSnapshot.preampLinear, 1)

        controller.setEnabled(true)
        XCTAssertTrue(controller.settings.enabled)
        XCTAssertEqual(controller.settings.preset, "Flat")
        var generation = controller.currentSnapshot.generation
        XCTAssertGreaterThan(generation, initialGeneration)
        XCTAssertTrue(controller.currentSnapshot.settings.enabled)
        var active = try activeObject(store)
        XCTAssertEqual(active["enabled"] as? Bool, true)
        XCTAssertEqual(active["preset"] as? String, "Flat")

        controller.applyPreset("Bass boost")
        XCTAssertTrue(controller.settings.enabled)
        XCTAssertEqual(controller.settings.preset, "Bass boost")
        XCTAssertEqual(
            controller.settings.preamp,
            EqualizerSettings.builtInPresets[1].preamp,
            accuracy: 1e-9
        )
        XCTAssertEqual(controller.settings.bands, EqualizerSettings.builtInPresets[1].bands)
        let afterPreset = controller.currentSnapshot.generation
        XCTAssertGreaterThan(afterPreset, generation)
        generation = afterPreset
        XCTAssertEqual(controller.currentSnapshot.settings.preset, "Bass boost")
        XCTAssertEqual(
            controller.currentSnapshot.preampLinear,
            Float(EqualizerDSP.linearPreamp(controller.settings.preamp))
        )
        active = try activeObject(store)
        XCTAssertEqual(active["preset"] as? String, "Bass boost")
        XCTAssertEqual(
            try XCTUnwrap(doubleValue(active["preamp"])),
            EqualizerSettings.builtInPresets[1].preamp,
            accuracy: 1e-9
        )
        let storedBands = try XCTUnwrap(active["bands"] as? [[String: Any]])
        XCTAssertEqual(storedBands.count, 5)
        XCTAssertEqual(try XCTUnwrap(doubleValue(storedBands[0]["gain"])), 6)

        controller.setPreamp(-99)
        XCTAssertEqual(controller.settings.preamp, -24)
        XCTAssertEqual(controller.settings.preset, "")
        let afterPreamp = controller.currentSnapshot.generation
        XCTAssertGreaterThan(afterPreamp, generation)
        generation = afterPreamp
        XCTAssertEqual(controller.currentSnapshot.settings.preamp, -24)
        active = try activeObject(store)
        XCTAssertEqual(try XCTUnwrap(doubleValue(active["preamp"])), -24)
        XCTAssertNil(active["preset"])

        controller.applyPreset("Vocal")
        XCTAssertEqual(controller.settings.preset, "Vocal")
        XCTAssertTrue(controller.settings.enabled)
        generation = controller.currentSnapshot.generation

        controller.setBandGain(at: 0, to: 99)
        XCTAssertEqual(controller.settings.bands[0].gain, 12)
        XCTAssertEqual(controller.settings.preset, "")
        let afterBand = controller.currentSnapshot.generation
        XCTAssertGreaterThan(afterBand, generation)
        generation = afterBand
        XCTAssertEqual(controller.currentSnapshot.settings.bands[0].gain, 12)
        active = try activeObject(store)
        XCTAssertNil(active["preset"])
        let bandAfterEdit = try XCTUnwrap(active["bands"] as? [[String: Any]])
        XCTAssertEqual(try XCTUnwrap(doubleValue(bandAfterEdit[0]["gain"])), 12)

        // Unknown preset names and out-of-range band indices are no-ops.
        controller.applyPreset("No such preset")
        XCTAssertEqual(controller.currentSnapshot.generation, generation)
        controller.setBandGain(at: 99, to: 3)
        XCTAssertEqual(controller.currentSnapshot.generation, generation)

        controller.reset()
        XCTAssertEqual(controller.settings, .flat)
        XCTAssertGreaterThan(controller.currentSnapshot.generation, generation)
        let resetEnvelope = try decodeEnvelope(try XCTUnwrap(store.string("equalizer_json")))
        XCTAssertEqual((resetEnvelope["version"] as? NSNumber)?.intValue, 1)
        let resetActive = try XCTUnwrap(resetEnvelope["active"] as? [String: Any])
        XCTAssertEqual(resetActive["enabled"] as? Bool, false)
        XCTAssertEqual(resetActive["preset"] as? String, "Flat")
        XCTAssertEqual(try XCTUnwrap(doubleValue(resetActive["preamp"])), 0)
        XCTAssertEqual((resetActive["bands"] as? [[String: Any]])?.count, 5)

        let reloaded = EqualizerController(settings: store)
        XCTAssertEqual(reloaded.settings, .flat)
        XCTAssertEqual(reloaded.currentSnapshot.generation, 0)
    }

    // MARK: - DSP magnitude response

    func testDSPMagnitudeResponse() {
        // Flat is bypassed; even enabled flat is unity.
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: .flat, at: 1000), 1, accuracy: 1e-9)
        var enabledFlat = EqualizerSettings.flat
        enabledFlat.enabled = true
        for frequency in [20.0, 100.0, 1000.0, 10000.0, 20000.0] {
            XCTAssertEqual(
                EqualizerDSP.magnitudeResponse(for: enabledFlat, at: frequency),
                1,
                accuracy: 1e-6,
                "flat at \(frequency)"
            )
        }

        // Low shelf boosts lows and not highs.
        let lowShelf = EqualizerSettings(
            enabled: true,
            preamp: 0,
            preset: "",
            bands: [EQBand(type: .lowShelf, frequency: 100, gain: 6, q: 0.707, enabled: true)]
        )
        let lowBoost = EqualizerDSP.magnitudeResponse(for: lowShelf, at: 30)
        let lowHigh = EqualizerDSP.magnitudeResponse(for: lowShelf, at: 10000)
        XCTAssertGreaterThan(lowBoost, 1.5)
        XCTAssertEqual(lowHigh, 1, accuracy: 0.05)
        XCTAssertGreaterThan(lowBoost, lowHigh)

        // Peak gain at the centre frequency.
        let peak = EqualizerSettings(
            enabled: true,
            preamp: 0,
            preset: "",
            bands: [EQBand(type: .peak, frequency: 1000, gain: 6, q: 1, enabled: true)]
        )
        XCTAssertEqual(
            EqualizerDSP.magnitudeResponse(for: peak, at: 1000),
            pow(10, 6.0 / 20),
            accuracy: 0.01
        )
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: peak, at: 100), 1, accuracy: 0.05)
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: peak, at: 10000), 1, accuracy: 0.05)
        XCTAssertEqual(EqualizerDSP.bandResponse(peak.bands[0], at: 1000), 6, accuracy: 0.01)

        // High shelf boosts highs and not lows.
        let highShelf = EqualizerSettings(
            enabled: true,
            preamp: 0,
            preset: "",
            bands: [EQBand(type: .highShelf, frequency: 5000, gain: 6, q: 0.707, enabled: true)]
        )
        let highBoost = EqualizerDSP.magnitudeResponse(for: highShelf, at: 15000)
        let highLow = EqualizerDSP.magnitudeResponse(for: highShelf, at: 30)
        XCTAssertGreaterThan(highBoost, 1.5)
        XCTAssertEqual(highLow, 1, accuracy: 0.05)

        // Preamp scales the response; disabled settings bypass.
        var preampSettings = enabledFlat
        preampSettings.preamp = -6
        XCTAssertEqual(
            EqualizerDSP.magnitudeResponse(for: preampSettings, at: 1000),
            pow(10, -6.0 / 20),
            accuracy: 0.001
        )
        preampSettings.preamp = 6
        XCTAssertEqual(
            EqualizerDSP.magnitudeResponse(for: preampSettings, at: 1000),
            pow(10, 6.0 / 20),
            accuracy: 0.001
        )
        var disabledPeak = peak
        disabledPeak.enabled = false
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: disabledPeak, at: 1000), 1, accuracy: 1e-9)
    }

    func testDSPAllBandShapes() throws {
        func settings(_ band: EQBand) -> EqualizerSettings {
            EqualizerSettings(enabled: true, preamp: 0, preset: "", bands: [band])
        }

        let lowPass = settings(EQBand(type: .lowPass, frequency: 1000, gain: 0, q: 0.707, enabled: true))
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: lowPass, at: 100), 1, accuracy: 0.05)
        XCTAssertLessThan(EqualizerDSP.magnitudeResponse(for: lowPass, at: 10000), 0.1)

        let highPass = settings(EQBand(type: .highPass, frequency: 1000, gain: 0, q: 0.707, enabled: true))
        XCTAssertLessThan(EqualizerDSP.magnitudeResponse(for: highPass, at: 100), 0.1)
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: highPass, at: 10000), 1, accuracy: 0.05)

        let notch = settings(EQBand(type: .notch, frequency: 1000, gain: 0, q: 2, enabled: true))
        XCTAssertLessThan(EqualizerDSP.magnitudeResponse(for: notch, at: 1000), 0.001)
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: notch, at: 100), 1, accuracy: 0.05)
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: notch, at: 10000), 1, accuracy: 0.05)

        let bandPass = settings(EQBand(type: .bandPass, frequency: 1000, gain: 0, q: 2, enabled: true))
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: bandPass, at: 1000), 1, accuracy: 0.01)
        XCTAssertLessThan(EqualizerDSP.magnitudeResponse(for: bandPass, at: 100), 0.1)
        XCTAssertLessThan(EqualizerDSP.magnitudeResponse(for: bandPass, at: 10000), 0.1)

        // Disabled bands contribute nothing.
        let disabledBand = settings(EQBand(type: .peak, frequency: 1000, gain: 12, q: 1, enabled: false))
        XCTAssertEqual(EqualizerDSP.magnitudeResponse(for: disabledBand, at: 1000), 1, accuracy: 1e-9)

        // Invalid bands have no coefficients.
        XCTAssertNil(
            EqualizerDSP.coefficients(
                for: EQBand(type: .peak, frequency: 0, gain: 0, q: 1, enabled: true)
            )
        )
        XCTAssertNil(
            EqualizerDSP.coefficients(
                for: EQBand(type: .peak, frequency: 1000, gain: 0, q: 0, enabled: true)
            )
        )
        XCTAssertNil(
            EqualizerDSP.coefficients(
                for: EQBand(type: .peak, frequency: 24000, gain: 0, q: 1, enabled: true),
                sampleRate: 48000
            )
        )
        XCTAssertNil(
            EqualizerDSP.coefficients(
                for: EQBand(type: .peak, frequency: 1000, gain: 0, q: 1, enabled: true),
                sampleRate: 0
            )
        )

        XCTAssertEqual(EqualizerDSP.curveHeadroom(bands: EqualizerSettings.flat.bands), 0)
        let bassBoost = try XCTUnwrap(
            EqualizerSettings.builtInPresets.first(where: { $0.name == "Bass boost" })
        )
        XCTAssertLessThan(EqualizerDSP.curveHeadroom(bands: bassBoost.bands), 0)
    }

    func testVDSPBiquadMatchesDirectFormReference() throws {
        let band = EQBand(type: .lowShelf, frequency: 60, gain: 6, q: 0.707, enabled: true)
        let coefficients = try XCTUnwrap(
            EqualizerDSP.coefficients(for: band, sampleRate: 48000)
        )

        let count = 128
        var input = [Float](repeating: 0, count: count)
        input[0] = 1
        var output = [Float](repeating: 0, count: count)
        var delay = [Float](repeating: 0, count: 2 * 1 + 2)

        let setup = try XCTUnwrap(coefficients.vDSP.withUnsafeBufferPointer { buffer in
            vDSP_biquad_CreateSetup(buffer.baseAddress!, 1)
        })
        defer { vDSP_biquad_DestroySetup(setup) }

        input.withUnsafeBufferPointer { x in
            output.withUnsafeMutableBufferPointer { y in
                delay.withUnsafeMutableBufferPointer { d in
                    vDSP_biquad(
                        setup,
                        d.baseAddress!,
                        x.baseAddress!,
                        1,
                        y.baseAddress!,
                        1,
                        vDSP_Length(count)
                    )
                }
            }
        }

        // Direct-form reference:
        // y[n] = b0 x[n] + b1 x[n-1] + b2 x[n-2] - a1 y[n-1] - a2 y[n-2].
        var reference = [Double](repeating: 0, count: count)
        for n in 0..<count {
            let x0 = Double(input[n])
            let x1 = n >= 1 ? Double(input[n - 1]) : 0
            let x2 = n >= 2 ? Double(input[n - 2]) : 0
            let y1 = n >= 1 ? reference[n - 1] : 0
            let y2 = n >= 2 ? reference[n - 2] : 0
            reference[n] = coefficients.b0 * x0
                + coefficients.b1 * x1
                + coefficients.b2 * x2
                - coefficients.a1 * y1
                - coefficients.a2 * y2
        }
        for n in 0..<count {
            XCTAssertEqual(
                Double(output[n]),
                reference[n],
                accuracy: 1e-3,
                "vDSP impulse response sample \(n)"
            )
        }
    }

    // MARK: - Tap attachment

    @MainActor
    func testTapEligibilityAndAttach() async throws {
        XCTAssertTrue(EqualizerTap.isHLS(url: URL(string: "https://example.com/live/stream.M3U8")))
        XCTAssertTrue(EqualizerTap.isHLS(url: URL(string: "https://example.com/a.m3u8?token=1")))
        XCTAssertFalse(EqualizerTap.isHLS(url: URL(string: "https://example.com/track.mp3")))
        XCTAssertFalse(EqualizerTap.isHLS(url: nil))

        let store = try makeStore()
        let controller = EqualizerController(settings: store)

        // HLS items are ineligible and must not receive an audio mix.
        let hlsURL = try XCTUnwrap(URL(string: "https://example.com/stream/playlist.m3u8"))
        let hlsItem = AVPlayerItem(url: hlsURL)
        XCTAssertFalse(EqualizerTap.isEligible(item: hlsItem))
        controller.attach(to: hlsItem)
        XCTAssertNil(hlsItem.audioMix)

        // Tap creation itself should succeed in the simulator.
        let tap = EqualizerTap.makeTap(state: EqualizerTapState(settings: .flat))
        XCTAssertNotNil(tap)

        // Local WAV item is eligible and gets a mix with a tap processor.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ryotunes-eq-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let wavURL = root.appendingPathComponent("tone.wav")
        try writeEqualizerTestWAV(to: wavURL)

        let asset = AVURLAsset(url: wavURL)
        let loadedTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertFalse(loadedTracks.isEmpty, "test WAV should have an audio track")

        let localItem = AVPlayerItem(asset: asset)
        XCTAssertTrue(EqualizerTap.isEligible(item: localItem))
        controller.attach(to: localItem)

        if localItem.asset.tracks(withMediaType: .audio).isEmpty {
            // Some simulator runtimes may not expose the item's track
            // synchronously; give the async fallback a moment.
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        if !localItem.asset.tracks(withMediaType: .audio).isEmpty {
            XCTAssertNotNil(localItem.audioMix)
            XCTAssertEqual(localItem.audioMix?.inputParameters.count, 1)
            XCTAssertNotNil(localItem.audioMix?.inputParameters.first?.audioTapProcessor)
        }
    }
}
