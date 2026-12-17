import XCTest
import Foundation

@testable import LibDCSwift

// MARK: - DiveEvent Tests

/// Intent: Events are safety-relevant, so each kind needs its own clear
/// wording: two kinds that read the same cannot be told apart in a logbook.

final class DiveEventTests: XCTestCase {

    func testEveryKindHasItsOwnDescription() {
        let descriptions = DiveEvent.Kind.allCases.map(\.description)
        XCTAssertFalse(descriptions.contains(""))
        XCTAssertEqual(Set(descriptions).count, DiveEvent.Kind.allCases.count)
    }

    func testPhasesOfTheSameKindAreDistinct() {
        XCTAssertNotEqual(DiveEvent(.safetyStop, phase: .begin), DiveEvent(.safetyStop, phase: .end))
    }
}

// MARK: - DiveData Tests

/// Intent: DiveData is what Diver stores and compares, so it must keep every
/// value it is given and survive being saved and loaded.

final class DiveDataTests: XCTestCase {

    /// Intent: Diver will save dives and read them back. A value lost on the
    /// way would change the logbook without any error.
    func testDiveSurvivesEncodingAndDecoding() throws {
        let dive = DiveData(
            number: 3, fingerprint: Data([1, 2, 3]), datetime: Date(timeIntervalSince1970: 1_700_000_000),
            timeZoneOffset: 3600, maxDepth: 30, avgDepth: 15, divetime: 1800,
            profile: [DiveProfilePoint(
                time: 10, depth: 5, temperature: 20,
                tankPressures: [TankPressure(tank: 0, pressure: 200)],
                ppo2Readings: [PPO2Reading(sensor: nil, value: 1.3), PPO2Reading(sensor: 0, value: 1.2)],
                events: [DiveEvent(.safetyStop, phase: .begin, value: 2)], ndl: 600, cns: 4
            )],
            gasMixes: [GasMix(helium: 0.45, oxygen: 0.18, nitrogen: 0.37, usage: .diluent)],
            tanks: [.init(volume: 12, workingPressure: 232, beginPressure: 200, endPressure: 50, gasMix: 0, usage: .sidemount)],
            salinity: .init(water: .salt, density: 1025), atmospheric: 1.013,
            surfaceTemperature: 22, minTemperature: 18, maxTemperature: 22,
            diveMode: .closedCircuit, decoModel: .init(type: .buhlmann, conservatism: 0, gfLow: 30, gfHigh: 70),
            location: .init(latitude: 27.5, longitude: -80.3), maxCNS: 12
        )
        let decoded = try JSONDecoder().decode(DiveData.self, from: JSONEncoder().encode(dive))

        XCTAssertEqual(decoded, dive)
        XCTAssertEqual(decoded.hashValue, dive.hashValue)
    }

    func testDiveDataStoresAllFields() {
        let dive = makeDiveData(
            number: 42,
            maxDepth: 30.5,
            avgDepth: 18.2,
            divetime: 3600
        )
        XCTAssertEqual(dive.number, 42)
        XCTAssertEqual(dive.maxDepth, 30.5)
        XCTAssertEqual(dive.avgDepth, 18.2)
        XCTAssertEqual(dive.divetime, 3600)
    }

    // MARK: - Nested Type Tests

    /// Intent: Tank data represents physical gas cylinders. Every field matters
    /// for gas consumption calculations and safety planning.

    func testTankInitStoresAllFields() {
        let tank = DiveData.Tank(
            volume: 12.0,
            workingPressure: 232.0,
            beginPressure: 210.0,
            endPressure: 50.0,
            gasMix: 0,
            usage: .oxygen
        )
        XCTAssertEqual(tank.volume, 12.0)
        XCTAssertEqual(tank.workingPressure, 232.0)
        XCTAssertEqual(tank.beginPressure, 210.0)
        XCTAssertEqual(tank.endPressure, 50.0)
        XCTAssertEqual(tank.gasMix, 0)
    }

    /// Intent: Location data ties dives to physical places on a map.
    /// Altitude is optional since most dives are at sea level.

    func testLocationWithoutAltitude() {
        let loc = DiveData.Location(latitude: 27.5, longitude: -80.3)
        XCTAssertEqual(loc.latitude, 27.5)
        XCTAssertEqual(loc.longitude, -80.3)
        XCTAssertNil(loc.altitude)
    }

    func testLocationWithAltitude() {
        let loc = DiveData.Location(latitude: 47.0, longitude: 8.0, altitude: 430.0)
        XCTAssertEqual(loc.altitude, 430.0)
    }

    /// Intent: DecoModel captures the decompression algorithm the dive computer used.
    /// For Bühlmann, gradient factors are critical safety parameters.

    func testDecoModelBuhlmannWithGradientFactors() {
        let model = DiveData.DecoModel(type: .buhlmann, conservatism: 0, gfLow: 30, gfHigh: 70)
        XCTAssertEqual(model.gfLow, 30)
        XCTAssertEqual(model.gfHigh, 70)
    }

    func testDecoModelDescriptionIncludesGradientFactors() {
        let model = DiveData.DecoModel(type: .buhlmann, conservatism: 0, gfLow: 30, gfHigh: 70)
        XCTAssertTrue(model.description.contains("30"), "Description should include GF low")
        XCTAssertTrue(model.description.contains("70"), "Description should include GF high")
    }

    /// Intent: Every model a computer can report needs its own name on screen.
    func testEveryDecoModelHasItsOwnDescription() {
        typealias Model = DiveData.DecoModel
        XCTAssertEqual(Model(type: .none, conservatism: 2).description, "None")
        XCTAssertEqual(Model(type: .vpm, conservatism: 0).description, "VPM")
        XCTAssertEqual(Model(type: .vpm, conservatism: 3).description, "VPM (3)")
        let names = [Model.DecoType.none, .buhlmann, .vpm, .rgbm, .dciem].map(\.description)
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertEqual(DiveEvent(.ascent).description, DiveEvent.Kind.ascent.description)
    }

    /// Intent: DiveMode tells the user what kind of diving was done.
    /// Each mode has distinct implications for gas planning and risk.

    func testDiveModeDescriptionsAreMeaningful() {
        let modes: [DiveData.DiveMode] = [
            .freedive, .gauge, .openCircuit, .closedCircuit, .semiClosedCircuit
        ]
        for mode in modes {
            XCTAssertFalse(mode.description.isEmpty)
            XCTAssertNotEqual(mode.description, "Unknown",
                "Every dive mode should have a specific description")
        }
    }
}

// MARK: - DiveProfilePoint Tests

/// Intent: Profile points are the time-series backbone of a dive profile chart.
/// The required fields (time, depth) are always present; everything else is optional
/// because different dive computers report different sensors.

final class DiveProfilePointTests: XCTestCase {

    func testMinimalProfilePoint() {
        let point = DiveProfilePoint(time: 60.0, depth: 15.0)
        XCTAssertEqual(point.time, 60.0)
        XCTAssertEqual(point.depth, 15.0)
        XCTAssertNil(point.temperature)
        XCTAssertTrue(point.tankPressures.isEmpty)
        XCTAssertTrue(point.events.isEmpty)
    }

    func testProfilePointWithEvents() {
        let point = DiveProfilePoint(
            time: 120.0,
            depth: 25.0,
            events: [DiveEvent(.ascent), DiveEvent(.decoStop)]
        )
        XCTAssertEqual(point.events.count, 2)
        XCTAssertTrue(point.events.contains(DiveEvent(.ascent)))
    }
}

// MARK: - GasMix Tests

/// Intent: Gas mixes define what the diver is breathing. Incorrect percentages
/// could lead to wrong gas consumption or decompression calculations in the app.
/// The model must faithfully store all components.

final class GasMixTests: XCTestCase {

    func testAirMixPercentages() {
        let air = GasMix(helium: 0.0, oxygen: 0.21, nitrogen: 0.79, usage: .none)
        XCTAssertEqual(air.oxygen, 0.21, accuracy: 0.001)
        XCTAssertEqual(air.nitrogen, 0.79, accuracy: 0.001)
        XCTAssertEqual(air.helium, 0.0, accuracy: 0.001)
    }

    func testTrimixPercentages() {
        // 18/45 trimix: 18% O2, 45% He, 37% N2
        let trimix = GasMix(helium: 0.45, oxygen: 0.18, nitrogen: 0.37, usage: .none)
        XCTAssertEqual(trimix.oxygen, 0.18, accuracy: 0.001)
        XCTAssertEqual(trimix.helium, 0.45, accuracy: 0.001)
        let total = trimix.oxygen + trimix.helium + trimix.nitrogen
        XCTAssertEqual(total, 1.0, accuracy: 0.001,
            "Gas percentages should sum to 1.0")
    }

    func testUsageFieldIsPreserved() {
        let decoO2 = GasMix(helium: 0.0, oxygen: 1.0, nitrogen: 0.0, usage: .oxygen)
        XCTAssertEqual(decoO2.usage, .oxygen)

        let diluent = GasMix(helium: 0.0, oxygen: 0.21, nitrogen: 0.79, usage: .diluent)
        XCTAssertEqual(diluent.usage, .diluent)
    }
}

// MARK: - Test Helpers

private func makeDiveData(
    number: Int = 1,
    maxDepth: Double = 20.0,
    avgDepth: Double = 12.0,
    divetime: TimeInterval = 1800
) -> DiveData {
    DiveData(
        number: number,
        datetime: Date(),
        maxDepth: maxDepth,
        avgDepth: avgDepth,
        divetime: divetime
    )
}
