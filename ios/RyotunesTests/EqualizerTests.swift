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

    // MARK: - Profile parser (Go internal/eq/text.go parity)

    func testParserAutoEQProfile() throws {
        let profile = """
        # AutoEQ profile
        Preamp: -6.2 dB
        Filter 1: ON LSC Fc 105 Hz Gain 4.0 dB Q 0.707
        Filter 2: ON PK Fc 31 Hz Gain 4.5 dB Q 1.41
        Filter 3: ON PK Fc 86 Hz Gain -2.1 dB Q 0.71
        Filter 4: ON PK Fc 220 Hz Gain 3.2 dB Q 1.20
        Filter 5: ON PK Fc 540 Hz Gain -1.8 dB Q 2.10
        Filter 6: ON PK Fc 1300 Hz Gain 2.4 dB Q 1.10
        Filter 7: ON PK Fc 3100 Hz Gain -3.0 dB Q 2.40
        Filter 8: ON PK Fc 6100 Hz Gain 2.2 dB Q 1.80
        Filter 9: OFF PK Fc 9000 Hz Gain -1.5 dB Q 1.00
        Filter 10: ON HSC Fc 12000 Hz Gain -3.0 dB Q 0.707
        """
        let parsed = try EqualizerProfileParser.parse(profile)
        XCTAssertEqual(parsed.preamp, -6.2)
        XCTAssertEqual(parsed.bands.count, 10)
        XCTAssertEqual(parsed.warnings, [])
        XCTAssertEqual(parsed.bands[0].type, .lowShelf)
        XCTAssertEqual(parsed.bands[9].type, .highShelf)
        XCTAssertFalse(parsed.bands[8].enabled)
        XCTAssertEqual(parsed.bands[1].frequency, 31)
        XCTAssertEqual(parsed.bands[1].gain, 4.5)
        XCTAssertEqual(parsed.bands[1].q, 1.41)
        XCTAssertTrue(parsed.bands[0].enabled)
    }

    func testParserUnnumberedAPOWithBOMAndModal() throws {
        let text = "\u{FEFF}Preamp: -6.4 dB\r\nFilter: ON PEQ Fc 1000 Hz Gain 3 dB Q 1.2\r\nFilter: ON Modal Fc 2500 Hz Gain -2 dB Q 2\r\n"
        let parsed = try EqualizerProfileParser.parse(text)
        XCTAssertEqual(parsed.preamp, -6.4)
        XCTAssertEqual(parsed.bands.count, 2)
        XCTAssertEqual(parsed.bands.map(\.type), [.peak, .peak])
        XCTAssertEqual(
            parsed.warnings,
            ["Line 3 Modal filter was approximated with a peak filter."]
        )
    }

    func testParserEveryFilterAlias() throws {
        let aliases: [(String, EQBandType)] = [
            ("PK", .peak), ("PEAK", .peak), ("PEQ", .peak),
            ("LSC", .lowShelf), ("LS", .lowShelf),
            ("HSC", .highShelf), ("HS", .highShelf),
            ("LP", .lowPass), ("LPQ", .lowPass),
            ("HP", .highPass), ("HPQ", .highPass),
            ("NO", .notch), ("NOTCH", .notch),
            ("BP", .bandPass)
        ]
        for (alias, expected) in aliases {
            let gain = (expected == .peak || expected == .lowShelf || expected == .highShelf)
                ? " Gain 2.5 dB"
                : ""
            let text = "Filter 1: ON \(alias) Fc 1000 Hz\(gain) Q 1.25\n"
            let parsed = try EqualizerProfileParser.parse(text)
            XCTAssertEqual(parsed.warnings, [], alias)
            XCTAssertEqual(parsed.bands.count, 1, alias)
            XCTAssertEqual(parsed.bands[0].type, expected, alias)
            XCTAssertEqual(parsed.bands[0].frequency, 1000, alias)
            XCTAssertEqual(parsed.bands[0].gain, gain.isEmpty ? 0 : 2.5, accuracy: 1e-9, alias)
            XCTAssertEqual(parsed.bands[0].q, 1.25, accuracy: 1e-9, alias)
        }

        let modal = try EqualizerProfileParser.parse(
            "Filter: ON MODAL Fc 1000 Hz Gain 1 dB Q 1\n"
        )
        XCTAssertEqual(modal.bands.map(\.type), [.peak])
        XCTAssertEqual(
            modal.warnings,
            ["Line 1 Modal filter was approximated with a peak filter."]
        )
    }

    func testParserBandwidthClampAndOverflow() throws {
        var text = "Preamp: -99 dB\n"
        text += "Filter 1: ON HP Fc 5 Hz Q 0.01\n"
        text += "Filter 2: ON LP Fc 25000 Hz BW Oct 1.5\n"
        for index in 3...22 {
            text += "Filter \(index): ON PK Fc 1000 Hz Gain \(index - 10) dB Q 1\n"
        }
        let parsed = try EqualizerProfileParser.parse(text)
        XCTAssertEqual(parsed.preamp, -24)
        XCTAssertEqual(parsed.bands.count, 20)
        XCTAssertEqual(parsed.bands[0].type, .highPass)
        XCTAssertEqual(parsed.bands[1].type, .lowPass)
        XCTAssertEqual(parsed.bands[0].frequency, 20)
        XCTAssertEqual(parsed.bands[0].q, 0.1, accuracy: 1e-12)
        XCTAssertEqual(parsed.bands[1].frequency, 20000)
        XCTAssertEqual(parsed.bands[1].q, 0.1, accuracy: 1e-12)
        XCTAssertTrue(parsed.warnings.contains("Line 1 preamp was clamped to -24."))
        XCTAssertTrue(parsed.warnings.contains("Line 2 frequency was clamped to 20."))
        XCTAssertTrue(parsed.warnings.contains("Line 2 Q was clamped to 0.1."))
        XCTAssertTrue(parsed.warnings.contains("Line 3 frequency was clamped to 20000."))
        XCTAssertTrue(parsed.warnings.contains("Line 3 converted Q was clamped to 0.1."))
        XCTAssertEqual(
            parsed.warnings.last,
            "The profile has 22 filters; kept the 20 most significant filters."
        )
    }

    func testParserShelfSlopeVariants() throws {
        let text = """
        Filter: ON LSC 6 dB Fc 80 Hz Gain 4 dB
        Filter: ON HSC 12dB Fc 12000 Hz Gain -2 dB
        Filter: ON LS 6dB Fc 100 Hz Gain 3 dB
        Filter: ON HS 12 dB Fc 10000 Hz Gain 2 dB
        """
        let parsed = try EqualizerProfileParser.parse(text)
        XCTAssertEqual(parsed.bands.count, 4)
        XCTAssertEqual(
            parsed.bands.map(\.type),
            [.lowShelf, .highShelf, .lowShelf, .highShelf]
        )
        for band in parsed.bands {
            XCTAssertEqual(band.q, 0.707, accuracy: 1e-12)
        }
        XCTAssertEqual(parsed.warnings, [
            "Line 1 shelf slope 6 dB was approximated with Q 0.707.",
            "Line 2 shelf slope 12 dB was approximated with Q 0.707.",
            "Line 3 shelf slope 6 dB was approximated with Q 0.707.",
            "Line 4 shelf slope 12 dB was approximated with Q 0.707."
        ])
    }

    func testParserChannelHandling() throws {
        let text = """
        Channel: L
        Filter: ON PK Fc 1000 Hz Gain 4 dB Q 1
        Channel: R
        Filter: ON PK Fc 1000 Hz Gain 4 dB Q 1
        Channel: all
        Filter: ON PK Fc 2000 Hz Gain 5 dB Q 1
        """
        let parsed = try EqualizerProfileParser.parse(text)
        XCTAssertEqual(parsed.bands.count, 2)
        XCTAssertEqual(parsed.bands.map(\.gain), [4, 5])
        XCTAssertEqual(parsed.bands.map(\.frequency), [1000, 2000])
        XCTAssertEqual(
            parsed.warnings,
            ["Only channel L was imported; channel R was skipped."]
        )
    }

    func testParserErrorsAndInvalidLines() throws {
        XCTAssertThrowsError(try EqualizerProfileParser.parse("Preamp: -6 dB\n")) { error in
            XCTAssertEqual(
                error as? EqualizerStorageError,
                .profileInvalid("The profile contains no filters.")
            )
        }
        XCTAssertThrowsError(
            try EqualizerProfileParser.parse(
                "Preamp: -6 dB\nFilter: ON IIR Order 2 Coefficients 1 0 0 1 0 0\n"
            )
        ) { error in
            XCTAssertEqual(
                error as? EqualizerStorageError,
                .profileInvalid("No supported Equalizer APO filters were found.")
            )
        }

        let text = """
        Preamp: nope dB
        not a line
        Filter: ON PK Fc nope Hz
        Filter: ON PK Fc 1000 Hz Gain 3 Q
        Filter: ON PK Fc 1000 Hz Gain 3 dB Q
        Filter: ON PK Fc 1000 Hz Gain 3 dB Q 1 extra
        Filter: ON PK Fc 1000 Hz Gain 3
        """
        let parsed = try EqualizerProfileParser.parse(text)
        XCTAssertEqual(parsed.preamp, 0)
        XCTAssertEqual(parsed.bands.count, 4)
        XCTAssertEqual(parsed.warnings, [
            "Line 1 has an invalid preamp; using 0 dB.",
            "Line 2 was not recognised and was skipped.",
            "Line 3 has an invalid frequency and was skipped.",
            "Line 4 has an invalid Gain value; using 0 dB.",
            "Line 5 has no Q value; using 1.",
            "Line 6 has unsupported trailing fields: extra.",
            "Line 7 has an invalid Gain value; using 0 dB."
        ])
        XCTAssertEqual(parsed.bands[0].gain, 0)
        XCTAssertEqual(parsed.bands[0].q, 1)
        XCTAssertEqual(parsed.bands[1].gain, 3)
        XCTAssertEqual(parsed.bands[1].q, 1)
        XCTAssertEqual(parsed.bands[2].gain, 3)
        XCTAssertEqual(parsed.bands[3].gain, 0)
    }

    func testParserFormatRoundTripAndNumberFormatting() throws {
        let original = EqualizerSettings(
            enabled: true,
            preamp: -4.75,
            preset: "",
            bands: [
                EQBand(type: .peak, frequency: 83.25, gain: 3.125, q: 1.414, enabled: true),
                EQBand(type: .lowShelf, frequency: 120, gain: -2.25, q: 0.707, enabled: false),
                EQBand(type: .highShelf, frequency: 10000, gain: 1.75, q: 0.8, enabled: true),
                EQBand(type: .lowPass, frequency: 19000, gain: 0, q: 0.65, enabled: true),
                EQBand(type: .highPass, frequency: 25, gain: 0, q: 0.9, enabled: true),
                EQBand(type: .notch, frequency: 60, gain: 0, q: 10, enabled: true),
                EQBand(type: .bandPass, frequency: 2400, gain: 0, q: 2.5, enabled: false)
            ]
        ).normalized()
        let formatted = EqualizerProfileParser.format(
            preamp: original.preamp,
            bands: original.bands
        )
        let parsed = try EqualizerProfileParser.parse(formatted)
        XCTAssertEqual(parsed.warnings, [])
        XCTAssertEqual(parsed.preamp, original.preamp)
        XCTAssertEqual(parsed.bands, original.bands)

        let simple = EqualizerProfileParser.format(
            preamp: 0,
            bands: [
                EQBand(type: .peak, frequency: 1000, gain: 0, q: 1, enabled: true)
            ]
        )
        XCTAssertEqual(
            simple,
            "# Ryotunes Parametric EQ export\nPreamp: 0 dB\nFilter 1: ON PK Fc 1000 Hz Gain 0 dB Q 1\n"
        )

        XCTAssertEqual(EqualizerProfileParser.number(1), "1")
        XCTAssertEqual(EqualizerProfileParser.number(0.707), "0.707")
        XCTAssertEqual(EqualizerProfileParser.number(-4.75), "-4.75")
        XCTAssertEqual(EqualizerProfileParser.number(83.25), "83.25")
        XCTAssertEqual(EqualizerProfileParser.number(1000000), "1000000")
        XCTAssertEqual(EqualizerProfileParser.number(1e-5), "0.00001")
    }

    func testParserSelectBandsPrefersEnabledFilters() throws {
        var text = "Filter 1: OFF HP Fc 30 Hz Q 0.707\n"
        for index in 0..<20 {
            text += "Filter \(index + 2): ON PK Fc \(100 + index * 100) Hz Gain 0.1 dB Q 1\n"
        }
        let parsed = try EqualizerProfileParser.parse(text)
        XCTAssertEqual(parsed.bands.count, 20)
        XCTAssertTrue(parsed.bands.allSatisfy { $0.enabled })
        XCTAssertEqual(
            parsed.warnings,
            ["The profile has 21 filters; kept the 20 most significant filters."]
        )
    }

    // MARK: - Preset model and storage

    func testPresetCodableAndBuiltinFlag() throws {
        let user = EqualizerPreset(
            name: "Mine",
            preamp: -2,
            bands: [EQBand(type: .peak, frequency: 1000, gain: 3, q: 1, enabled: true)]
        )
        XCTAssertFalse(user.builtin)
        XCTAssertFalse(user.isBuiltin)

        let data = try JSONEncoder().encode(user)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(object["name"] as? String, "Mine")
        XCTAssertNil(object["builtin"])
        XCTAssertEqual(try XCTUnwrap(doubleValue(object["preamp"])), -2)
        XCTAssertNotNil(object["bands"])
        XCTAssertEqual(try JSONDecoder().decode(EqualizerPreset.self, from: data), user)

        let builtinPreset = EqualizerPreset(name: "Flat", preamp: 0, bands: [], builtin: true)
        XCTAssertTrue(builtinPreset.builtin)
        XCTAssertTrue(builtinPreset.isBuiltin)
        let builtinData = try JSONEncoder().encode(builtinPreset)
        let builtinObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: builtinData) as? [String: Any]
        )
        XCTAssertEqual(builtinObject["builtin"] as? Bool, true)
        XCTAssertEqual(
            try JSONDecoder().decode(EqualizerPreset.self, from: builtinData),
            builtinPreset
        )

        let decodedWithoutFlag = try JSONDecoder().decode(
            EqualizerPreset.self,
            from: Data("{\"name\":\"X\",\"preamp\":1,\"bands\":[]}".utf8)
        )
        XCTAssertFalse(decodedWithoutFlag.builtin)
        XCTAssertTrue(EqualizerSettings.builtInPresets.allSatisfy { $0.builtin && $0.isBuiltin })
    }

    func testStoragePresetsEnvelopeAndNormalization() throws {
        let preset = EqualizerPreset(
            name: "  My Curve ",
            preamp: 99,
            bands: [EQBand(type: .peak, frequency: 5, gain: 50, q: 0, enabled: true)],
            builtin: false
        )
        let encoded = try XCTUnwrap(EqualizerStorage.encodePresets([preset]))
        let envelope = try decodeEnvelope(encoded)
        XCTAssertEqual((envelope["version"] as? NSNumber)?.intValue, 1)
        let stored = try XCTUnwrap(envelope["presets"] as? [[String: Any]])
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0]["name"] as? String, "My Curve")
        XCTAssertNil(stored[0]["builtin"])
        XCTAssertEqual(try XCTUnwrap(doubleValue(stored[0]["preamp"])), 12)

        let decoded = try XCTUnwrap(EqualizerStorage.decodePresets(encoded))
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].name, "My Curve")
        XCTAssertFalse(decoded[0].builtin)
        XCTAssertEqual(decoded[0].preamp, 12)
        XCTAssertEqual(decoded[0].bands[0].frequency, 20)
        XCTAssertEqual(decoded[0].bands[0].gain, 12)
        XCTAssertEqual(decoded[0].bands[0].q, 0.1)

        XCTAssertNil(EqualizerStorage.decodePresets(nil))
        XCTAssertNil(EqualizerStorage.decodePresets(""))
        XCTAssertNil(EqualizerStorage.decodePresets("{bad"))
        XCTAssertNil(EqualizerStorage.decodePresets("{\"version\":2,\"presets\":[]}"))
        XCTAssertNil(EqualizerStorage.decodePresets("{\"version\":1,\"presets\":\"bad\"}"))
        XCTAssertEqual(EqualizerStorage.decodePresets("{\"version\":1}")?.count, 0)
        XCTAssertEqual(
            EqualizerStorage.decodePresets("{\"version\":1,\"presets\":[]}")?.count,
            0
        )

        let raw = """
        {"version":1,"presets":[
          {"name":"Flat","preamp":0,"bands":[]},
          {"name":"  ","preamp":0,"bands":[]},
          {"name":"First","preamp":1,"bands":[]},
          {"name":"Second","builtin":true,"preamp":2,"bands":[]},
          {"name":"first","preamp":3,"bands":[]}
        ]}
        """
        let normalized = try XCTUnwrap(EqualizerStorage.decodePresets(raw))
        XCTAssertEqual(normalized.map(\.name), ["first", "Second"])
        XCTAssertEqual(normalized.map(\.preamp), [3, 2])
        XCTAssertTrue(normalized.allSatisfy { !$0.builtin })
    }

    func testStorageErrorMessages() {
        XCTAssertEqual(
            EqualizerStorageError.presetNameEmpty.errorDescription,
            "Equalizer preset name cannot be empty."
        )
        XCTAssertEqual(
            EqualizerStorageError.builtinPreset("Flat").errorDescription,
            "Equalizer preset “Flat” is built in and cannot be changed."
        )
        XCTAssertEqual(
            EqualizerStorageError.presetNotFound("Mine").errorDescription,
            "Equalizer preset “Mine” was not found."
        )
        XCTAssertEqual(
            EqualizerStorageError.presetsUnsupported.errorDescription,
            "Stored equalizer preset data is unsupported and was left untouched."
        )
        XCTAssertEqual(
            EqualizerStorageError.profileInvalid("Bad profile").errorDescription,
            "Bad profile"
        )
        XCTAssertEqual(
            EqualizerStorageError.profileInvalid("Bad profile").localizedDescription,
            "Bad profile"
        )
    }

    // MARK: - Controller presets

    @MainActor
    func testControllerPresetSaveUpsertDelete() async throws {
        let store = try makeStore()
        let controller = EqualizerController(settings: store)
        XCTAssertEqual(controller.presets.count, 10)
        XCTAssertTrue(controller.userPresets.isEmpty)
        XCTAssertFalse(controller.presetsBlocked)
        XCTAssertNil(store.string("equalizer_presets_json"))

        controller.setEnabled(true)
        controller.applyPreset("Bass boost")
        XCTAssertEqual(controller.settings.preset, "Bass boost")

        try controller.savePreset(named: "  My Bass  ")
        XCTAssertEqual(controller.settings.preset, "My Bass")
        XCTAssertTrue(controller.settings.enabled)
        XCTAssertEqual(controller.userPresets.count, 1)
        XCTAssertEqual(controller.userPresets[0].name, "My Bass")
        XCTAssertFalse(controller.userPresets[0].builtin)
        XCTAssertEqual(controller.userPresets[0].preamp, controller.settings.preamp)
        XCTAssertEqual(controller.userPresets[0].bands, controller.settings.bands)
        XCTAssertEqual(controller.presets.count, 11)
        XCTAssertEqual(controller.presets.last?.name, "My Bass")
        let stored = try decodeEnvelope(
            try XCTUnwrap(store.string("equalizer_presets_json"))
        )
        XCTAssertEqual((stored["version"] as? NSNumber)?.intValue, 1)
        let storedList = try XCTUnwrap(stored["presets"] as? [[String: Any]])
        XCTAssertEqual(storedList.count, 1)
        XCTAssertEqual(storedList[0]["name"] as? String, "My Bass")
        XCTAssertNil(storedList[0]["builtin"])
        let savedActive = try activeObject(store)
        XCTAssertEqual(savedActive["preset"] as? String, "My Bass")

        controller.applyPreset("my bass")
        XCTAssertEqual(controller.settings.preset, "My Bass")
        XCTAssertEqual(controller.settings.bands, controller.userPresets[0].bands)

        try controller.savePreset(named: "Second")
        XCTAssertEqual(controller.userPresets.map(\.name), ["My Bass", "Second"])
        controller.setBandGain(at: 0, to: 5)
        XCTAssertEqual(controller.settings.preset, "")
        try controller.savePreset(named: "my bass")
        XCTAssertEqual(controller.userPresets.map(\.name), ["my bass", "Second"])
        XCTAssertEqual(controller.userPresets[0].bands[0].gain, 5)
        XCTAssertEqual(controller.settings.preset, "my bass")

        let curve = controller.settings
        try controller.deletePreset(named: "MY BASS")
        XCTAssertEqual(controller.userPresets.map(\.name), ["Second"])
        XCTAssertEqual(controller.settings.preset, "")
        XCTAssertEqual(controller.settings.preamp, curve.preamp)
        XCTAssertEqual(controller.settings.bands, curve.bands)
        XCTAssertEqual(controller.settings.enabled, curve.enabled)
        let afterDelete = try decodeEnvelope(
            try XCTUnwrap(store.string("equalizer_presets_json"))
        )
        let afterList = try XCTUnwrap(afterDelete["presets"] as? [[String: Any]])
        XCTAssertEqual(afterList.compactMap { $0["name"] as? String }, ["Second"])
        let activeAfterDelete = try activeObject(store)
        XCTAssertNil(activeAfterDelete["preset"])

        controller.applyPreset("Flat")
        try controller.deletePreset(named: "Second")
        XCTAssertTrue(controller.userPresets.isEmpty)
        XCTAssertEqual(controller.settings.preset, "Flat")

        XCTAssertThrowsError(try controller.savePreset(named: "  ")) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .presetNameEmpty)
        }
        XCTAssertThrowsError(try controller.savePreset(named: "bass BOOST")) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .builtinPreset("bass BOOST"))
        }
        XCTAssertThrowsError(try controller.deletePreset(named: "Missing")) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .presetNotFound("Missing"))
        }
        XCTAssertThrowsError(try controller.deletePreset(named: "flat")) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .builtinPreset("flat"))
        }

        let before = controller.settings
        let generation = controller.currentSnapshot.generation
        controller.applyPreset("No such preset")
        XCTAssertEqual(controller.settings, before)
        XCTAssertEqual(controller.currentSnapshot.generation, generation)
    }

    @MainActor
    func testControllerPresetsBlockedKeyAndLoad() async throws {
        let store = try makeStore()
        let corrupt = "{\"version\":1,\"presets\":\"bad\"}"
        try store.set(corrupt, for: "equalizer_presets_json")
        let controller = EqualizerController(settings: store)
        XCTAssertTrue(controller.presetsBlocked)
        XCTAssertTrue(controller.userPresets.isEmpty)
        XCTAssertEqual(controller.presets.count, 10)
        XCTAssertEqual(controller.settings, .flat)

        XCTAssertThrowsError(try controller.savePreset(named: "Mine")) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .presetsUnsupported)
        }
        XCTAssertEqual(store.string("equalizer_presets_json"), corrupt)
        XCTAssertEqual(controller.settings, .flat)

        XCTAssertThrowsError(try controller.deletePreset(named: "Mine")) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .presetsUnsupported)
        }
        XCTAssertEqual(store.string("equalizer_presets_json"), corrupt)

        let profile = "Filter 1: ON PK Fc 1000 Hz Gain 3 dB Q 1\n"
        XCTAssertThrowsError(try controller.importProfile(profile, name: "Mine")) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .presetsUnsupported)
        }
        XCTAssertEqual(store.string("equalizer_presets_json"), corrupt)
        XCTAssertEqual(controller.settings, .flat)
        XCTAssertNil(store.string("equalizer_json"))
        XCTAssertThrowsError(try controller.importProfile(profile)) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .presetsUnsupported)
        }
        XCTAssertEqual(store.string("equalizer_presets_json"), corrupt)
        XCTAssertEqual(controller.settings, .flat)
        XCTAssertNil(store.string("equalizer_json"))

        let unknownVersion = "{\"version\":2,\"presets\":[]}"
        try store.set(unknownVersion, for: "equalizer_presets_json")
        let versioned = EqualizerController(settings: store)
        XCTAssertTrue(versioned.presetsBlocked)
        XCTAssertTrue(versioned.userPresets.isEmpty)
        XCTAssertEqual(store.string("equalizer_presets_json"), unknownVersion)

        let loadedStore = try makeStore()
        let validRaw = "{\"version\":1,\"presets\":[{\"name\":\"Mine\",\"preamp\":-2,\"bands\":[{\"type\":\"peak\",\"frequency\":1000,\"gain\":3,\"q\":1,\"enabled\":true}]}]}"
        try loadedStore.set(validRaw, for: "equalizer_presets_json")
        let loaded = EqualizerController(settings: loadedStore)
        XCTAssertFalse(loaded.presetsBlocked)
        XCTAssertEqual(loaded.userPresets.map(\.name), ["Mine"])
        XCTAssertEqual(loaded.userPresets[0].preamp, -2)
        XCTAssertEqual(loaded.presets.count, 11)
        XCTAssertEqual(loadedStore.string("equalizer_presets_json"), validRaw)
    }

    @MainActor
    func testControllerImportExport() async throws {
        let store = try makeStore()
        let controller = EqualizerController(settings: store)
        let text = """
        Preamp: -3 dB
        Filter 1: ON LSC Fc 100 Hz Gain 4 dB Q 0.707
        Filter 2: ON PK Fc 1000 Hz Gain -2 dB Q 1.4
        """
        let parsed = try controller.importProfile(text, name: "  Imported  ")
        XCTAssertEqual(parsed.warnings, [])
        XCTAssertEqual(parsed.preamp, -3)
        XCTAssertEqual(parsed.bands.count, 2)
        XCTAssertTrue(controller.settings.enabled)
        XCTAssertEqual(controller.settings.preamp, -3)
        XCTAssertEqual(controller.settings.preset, "Imported")
        XCTAssertEqual(controller.settings.bands.count, 2)
        XCTAssertEqual(controller.userPresets.count, 1)
        XCTAssertEqual(controller.userPresets[0].name, "Imported")
        XCTAssertFalse(controller.userPresets[0].builtin)
        XCTAssertEqual(controller.userPresets[0].preamp, -3)
        XCTAssertEqual(controller.userPresets[0].bands, controller.settings.bands)
        let importedActive = try activeObject(store)
        XCTAssertEqual(importedActive["preset"] as? String, "Imported")
        XCTAssertEqual(controller.currentSnapshot.settings.preset, "Imported")

        let exported = controller.exportProfile()
        let reparsed = try EqualizerProfileParser.parse(exported)
        XCTAssertEqual(reparsed.warnings, [])
        XCTAssertEqual(reparsed.preamp, controller.settings.preamp)
        XCTAssertEqual(reparsed.bands, controller.settings.bands)

        let anonymous = try controller.importProfile(text)
        XCTAssertEqual(anonymous.bands.count, 2)
        XCTAssertEqual(controller.settings.preset, "")
        XCTAssertTrue(controller.settings.enabled)
        XCTAssertEqual(controller.userPresets.count, 1)

        let before = controller.settings
        XCTAssertThrowsError(try controller.importProfile(text, name: "Flat")) { error in
            XCTAssertEqual(error as? EqualizerStorageError, .builtinPreset("Flat"))
        }
        XCTAssertThrowsError(
            try controller.importProfile("Preamp: -6 dB\n", name: "Bad")
        ) { error in
            XCTAssertEqual(
                error as? EqualizerStorageError,
                .profileInvalid("The profile contains no filters.")
            )
        }
        XCTAssertEqual(controller.settings, before)
        XCTAssertEqual(controller.userPresets.count, 1)

        let whitespaceName = try controller.importProfile(text, name: "   ")
        XCTAssertEqual(whitespaceName.bands.count, 2)
        XCTAssertEqual(controller.settings.preset, "")
        XCTAssertEqual(controller.userPresets.count, 1)
    }

    // MARK: - Controller band editor

    @MainActor
    func testControllerBandEditor() async throws {
        let store = try makeStore()
        let controller = EqualizerController(settings: store)
        XCTAssertEqual(controller.settings.bands.count, 5)
        controller.applyPreset("Vocal")
        XCTAssertEqual(controller.settings.preset, "Vocal")

        let beforeAdd = controller.currentSnapshot.generation
        controller.addBand()
        XCTAssertGreaterThan(controller.currentSnapshot.generation, beforeAdd)
        XCTAssertEqual(controller.settings.preset, "")
        XCTAssertEqual(controller.settings.bands.count, 6)
        let added = controller.settings.bands[2]
        XCTAssertEqual(added.type, .peak)
        XCTAssertEqual(added.frequency, 612)
        XCTAssertEqual(added.gain, 0)
        XCTAssertEqual(added.q, 1)
        XCTAssertTrue(added.enabled)
        XCTAssertEqual(
            controller.settings.bands.map(\.frequency),
            [80, 250, 612, 1500, 4000, 12000]
        )
        let storedActive = try activeObject(store)
        XCTAssertNil(storedActive["preset"])
        let storedBands = try XCTUnwrap(storedActive["bands"] as? [[String: Any]])
        XCTAssertEqual(storedBands.count, 6)
        XCTAssertEqual(try XCTUnwrap(doubleValue(storedBands[2]["frequency"])), 612)

        controller.applyPreset("Vocal")
        controller.setBandType(at: 1, to: .highShelf)
        XCTAssertEqual(controller.settings.bands[1].type, .highShelf)
        XCTAssertEqual(controller.settings.preset, "")

        controller.applyPreset("Vocal")
        controller.setBandFrequency(at: 1, to: 5)
        XCTAssertEqual(controller.settings.bands[1].frequency, 20)
        XCTAssertEqual(controller.settings.preset, "")

        controller.applyPreset("Vocal")
        controller.setBandQ(at: 1, to: 100)
        XCTAssertEqual(controller.settings.bands[1].q, 18)
        XCTAssertEqual(controller.settings.preset, "")

        controller.applyPreset("Vocal")
        controller.setBandEnabled(at: 1, false)
        XCTAssertFalse(controller.settings.bands[1].enabled)
        XCTAssertEqual(controller.settings.preset, "")

        controller.applyPreset("Vocal")
        controller.removeBand(at: 1)
        XCTAssertEqual(controller.settings.bands.count, 4)
        XCTAssertEqual(controller.settings.preset, "")

        let generation = controller.currentSnapshot.generation
        controller.removeBand(at: 99)
        controller.setBandType(at: 99, to: .peak)
        controller.setBandFrequency(at: 99, to: 1000)
        controller.setBandQ(at: 99, to: 1)
        controller.setBandEnabled(at: 99, true)
        XCTAssertEqual(controller.currentSnapshot.generation, generation)

        for _ in 0..<30 {
            controller.addBand()
        }
        XCTAssertEqual(controller.settings.bands.count, 20)
        let fullGeneration = controller.currentSnapshot.generation
        controller.addBand()
        XCTAssertEqual(controller.settings.bands.count, 20)
        XCTAssertEqual(controller.currentSnapshot.generation, fullGeneration)

        let emptyStore = try makeStore()
        try emptyStore.set(
            "{\"version\":1,\"active\":{\"enabled\":true,\"preamp\":0,\"bands\":[]}}",
            for: "equalizer_json"
        )
        let emptyController = EqualizerController(settings: emptyStore)
        emptyController.addBand()
        XCTAssertEqual(emptyController.settings.bands.count, 1)
        XCTAssertEqual(emptyController.settings.bands[0].frequency, 632)
        XCTAssertEqual(emptyController.settings.bands[0].type, .peak)
        XCTAssertEqual(emptyController.settings.preset, "")
        emptyController.addBand()
        XCTAssertEqual(
            emptyController.settings.bands.map(\.frequency),
            [632, 3555]
        )
    }
}
