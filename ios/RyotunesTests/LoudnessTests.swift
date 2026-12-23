import XCTest
@testable import Ryotunes

final class LoudnessTests: XCTestCase {

    // MARK: - gainDB (mirrors Go loudnessGain)

    func testGainDBNilAndNonFiniteReturnNil() {
        XCTAssertNil(LoudnessNormalization.gainDB(for: nil))
        XCTAssertNil(LoudnessNormalization.gainDB(for: Double.nan))
        XCTAssertNil(LoudnessNormalization.gainDB(for: Double.infinity))
        XCTAssertNil(LoudnessNormalization.gainDB(for: -Double.infinity))
    }

    func testGainDBNeverBoostsOrCutsNegligibly() {
        // gain = -7 - (loudness - 14); >= -0.05 → nil.
        XCTAssertNil(LoudnessNormalization.gainDB(for: 0))
        XCTAssertNil(LoudnessNormalization.gainDB(for: 4))
        XCTAssertNil(LoudnessNormalization.gainDB(for: 7))     // gain 0
        XCTAssertNil(LoudnessNormalization.gainDB(for: 7.05))  // gain -0.05 boundary
    }

    func testGainDBAttenuatesAndClampsAtMinus24() throws {
        XCTAssertEqual(try XCTUnwrap(LoudnessNormalization.gainDB(for: 10)), -3, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(LoudnessNormalization.gainDB(for: 14)), -7, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(LoudnessNormalization.gainDB(for: 100)), -24, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(LoudnessNormalization.gainDB(for: 7.1)), -0.1, accuracy: 0.0001)
    }

    // MARK: - effectiveVolume

    func testEffectiveVolumeNilGainReturnsClampedBase() {
        XCTAssertEqual(LoudnessNormalization.effectiveVolume(base: 0.5, gainDB: nil), 0.5, accuracy: 0.0001)
        XCTAssertEqual(LoudnessNormalization.effectiveVolume(base: 0, gainDB: nil), 0, accuracy: 0.0001)
        XCTAssertEqual(LoudnessNormalization.effectiveVolume(base: 1, gainDB: nil), 1, accuracy: 0.0001)
    }

    func testEffectiveVolumeClampsBaseAndResult() {
        XCTAssertEqual(LoudnessNormalization.effectiveVolume(base: -0.5, gainDB: nil), 0, accuracy: 0.0001)
        XCTAssertEqual(LoudnessNormalization.effectiveVolume(base: 1.5, gainDB: nil), 1, accuracy: 0.0001)
        // Positive gain (never produced by gainDB) still clamps to 1.
        XCTAssertEqual(LoudnessNormalization.effectiveVolume(base: 0.5, gainDB: 20), 1, accuracy: 0.0001)
        // Attenuation clamps at 0 for extreme gain.
        XCTAssertEqual(LoudnessNormalization.effectiveVolume(base: 1, gainDB: -400), 0, accuracy: 0.0001)
    }

    func testEffectiveVolumeAttenuatesByDecibels() {
        // -3 dB ≈ 0.707945 linear amplitude.
        XCTAssertEqual(
            LoudnessNormalization.effectiveVolume(base: 0.8, gainDB: -3),
            0.8 * pow(10.0, -3.0 / 20.0),
            accuracy: 0.0001
        )
        XCTAssertEqual(
            LoudnessNormalization.effectiveVolume(base: 1.0, gainDB: -24),
            pow(10.0, -24.0 / 20.0),
            accuracy: 0.0001
        )
        XCTAssertEqual(
            LoudnessNormalization.effectiveVolume(base: 0.5, gainDB: 0),
            0.5,
            accuracy: 0.0001
        )
    }
}
