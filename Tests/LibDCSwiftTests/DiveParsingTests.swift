import XCTest
import Foundation
import Clibdivecomputer

@testable import LibDCSwift

// MARK: - Dive Parsing Tests

/// Intent: A dive goes from the computer's raw bytes, through the driver, to
/// the values Diver stores. These tests run that whole path on a synthetic
/// dive, so a mistake anywhere along it shows as a wrong number here rather
/// than in someone's logbook.

final class DiveParsingTests: XCTestCase {

    private let psiPerUnit = 2 * 0.0689475729317831

    private func parse(_ dive: SyntheticShearwaterDive, number: Int = 1, fingerprint: Data? = nil) throws -> DiveData {
        try parse(dive.bytes, number: number, fingerprint: fingerprint)
    }

    private func parse(_ bytes: [UInt8], number: Int = 1, fingerprint: Data? = nil) throws -> DiveData {
        try GenericParser.parseDiveData(
            family: .shearwaterPetrel, model: 11, diveNumber: number,
            diveData: bytes, dataSize: bytes.count, fingerprint: fingerprint, context: nil
        )
    }

    private let simpleDive = SyntheticShearwaterDive(samples: [
        .init(depth: 5, temperature: 22, cns: 1, decoMinutes: 99),
        .init(depth: 30, temperature: 18, cns: 4, decoMinutes: 20),
        .init(depth: 4, temperature: 19, cns: 3, decoMinutes: 99)
    ])

    // MARK: - Summary

    func testSummaryComesFromTheComputer() throws {
        let dive = try parse(simpleDive, number: 7)

        XCTAssertEqual(dive.number, 7)
        XCTAssertEqual(dive.maxDepth, 30.5, accuracy: 0.001, "The computer's own maximum, not the deepest sample")
        XCTAssertEqual(dive.divetime, 1234)
        XCTAssertEqual(dive.avgDepth, 17.25, accuracy: 0.001, "Shearwater gives no average, so it comes from the profile")
        XCTAssertEqual(dive.diveMode, .openCircuit)
        XCTAssertEqual(dive.atmospheric ?? 0, 1.013, accuracy: 0.0001)
        XCTAssertEqual(dive.surfaceTemperature, 22)
        XCTAssertEqual(dive.minTemperature, 18)
        XCTAssertEqual(dive.maxTemperature, 22)
    }

    func testProfileHasOnePointPerSample() throws {
        let dive = try parse(simpleDive)

        XCTAssertEqual(dive.profile.map(\.time), [10, 20, 30])
        XCTAssertEqual(dive.profile.map(\.depth), [5, 30, 4])
        XCTAssertEqual(dive.profile.map(\.temperature), [22, 18, 19])
        XCTAssertEqual(dive.profile.map(\.ndl), [5940, 1200, 5940])
    }

    /// Intent: Oxygen toxicity builds up over a dive and can fall again on a
    /// low-oxygen stop. What matters for the dive is the peak.
    func testCNSIsTheHighestReached() throws {
        XCTAssertEqual(try XCTUnwrap(parse(simpleDive).maxCNS), 4, accuracy: 0.0001)
    }

    func testGasMixesAreReported() throws {
        let dive = try parse(simpleDive)

        XCTAssertEqual(dive.gasMixes.count, 1)
        XCTAssertEqual(dive.gasMixes.first?.oxygen ?? 0, 0.32, accuracy: 0.0001)
        XCTAssertEqual(dive.gasMixes.first?.usage, GasUsage.none)
        XCTAssertEqual(dive.profile.map(\.currentGas), [0, 0, 0])
    }

    func testDecompressionStopReachesThePoint() throws {
        let dive = try parse(SyntheticShearwaterDive(samples: [
            .init(depth: 40, decoStop: 6, decoMinutes: 3, timeToSurface: 9)
        ]))

        let point = try XCTUnwrap(dive.profile.first)
        XCTAssertNil(point.ndl)
        XCTAssertEqual(point.decoStop, 6)
        XCTAssertEqual(point.decoTime, 180)
        XCTAssertEqual(point.tts, 540)
    }

    /// Intent: A diver tags a heading at one moment. Repeating it on every later
    /// point would show them facing one way for the rest of the dive.
    func testBookmarkAndHeadingReachOnlyTheirOwnPoint() throws {
        let dive = try parse(SyntheticShearwaterDive(samples: [
            .init(depth: 5), .init(depth: 10, bookmark: true), .init(depth: 5)
        ]))

        XCTAssertEqual(dive.profile.map { $0.events.map(\.kind) }, [[], [.bookmark], []])
        XCTAssertEqual(dive.profile.map(\.bearing), [nil, 270, nil])
    }

    // MARK: - Identity

    /// Intent: Diver recognises a dive it already has by its fingerprint, so
    /// the bytes must arrive untouched, and the same dive parsed twice must
    /// compare equal.
    func testTheSameDiveParsedTwiceIsEqual() throws {
        let fingerprint = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let first = try parse(simpleDive, fingerprint: fingerprint)
        let second = try parse(simpleDive, fingerprint: fingerprint)

        XCTAssertEqual(first.fingerprint, fingerprint)
        XCTAssertEqual(first, second)
    }

    // MARK: - Date

    /// Intent: Most computers have a plain clock with no time zone, so the
    /// reading is taken to be local time.
    func testDateWithoutATimeZoneIsLocalTime() throws {
        let dive = try parse(simpleDive)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: dive.datetime)
        XCTAssertNil(dive.timeZoneOffset)
        XCTAssertEqual(components, DateComponents(year: 2023, month: 11, day: 14, hour: 22, minute: 13, second: 20))
    }

    /// Intent: A Teric or Tern records its own time zone. A dive made abroad and
    /// downloaded at home must keep the time it really happened.
    func testDateUsesTheComputersTimeZoneWhenItReportsOne() throws {
        for model: UInt8 in [8, 12] {
            var abroad = simpleDive
            abroad.model = model
            abroad.utcOffsetMinutes = 120
            abroad.daylightSaving = true
            let dive = try parse(abroad)

            XCTAssertEqual(dive.timeZoneOffset, 3 * 3600)
            XCTAssertEqual(dive.datetime, Date(timeIntervalSince1970: 1_700_000_000 - 3 * 3600))
        }
    }

    // MARK: - Settings

    func testSalinityKeepsTheDensity() throws {
        XCTAssertEqual(try parse(simpleDive).salinity, .init(water: .salt, density: 1020))

        var fresh = simpleDive
        fresh.density = 1000
        XCTAssertEqual(try parse(fresh).salinity, .init(water: .fresh, density: 1000))
    }

    func testGradientFactorsAreReportedForBuhlmann() throws {
        XCTAssertEqual(try parse(simpleDive).decoModel, .init(type: .buhlmann, conservatism: 0, gfLow: 30, gfHigh: 70))
    }

    /// Intent: "GF 0/0" reads as a real and extreme setting. Factors the
    /// computer did not give must be absent instead.
    func testUnavailableGradientFactorsAreNil() throws {
        var unavailable = simpleDive
        unavailable.gradientFactors = (0, 0)
        let model = try XCTUnwrap(parse(unavailable).decoModel)
        XCTAssertNil(model.gfLow)
        XCTAssertNil(model.gfHigh)
        XCTAssertEqual(model.description, "Bühlmann")

        var vpm = simpleDive
        vpm.decoModel = 1
        XCTAssertNil(try XCTUnwrap(parse(vpm).decoModel).gfLow)
    }

    /// Intent: The driver reports an altitude of zero because Shearwater does
    /// not record one; showing 0 m would be an invented measurement.
    func testLocationHasNoInventedAltitude() throws {
        var located = simpleDive
        located.location = (latitude: 2_750_000, longitude: -8_030_000)
        located.logVersion = 17
        XCTAssertEqual(try parse(located).location, .init(latitude: 27.5, longitude: -80.3))
        XCTAssertNil(try parse(simpleDive).location)
    }

    /// Intent: Without a satellite fix the position is left over or made up. It
    /// must not put a dive somewhere the diver never was.
    func testLocationWithoutASatelliteFixIsIgnored() throws {
        var located = simpleDive
        located.location = (latitude: 2_750_000, longitude: -8_030_000)
        located.logVersion = 17
        for status: UInt8 in [0, 1, 0x10, 0xFF] {
            located.locationStatus = status
            XCTAssertNil(try parse(located).location)
        }
    }

    // MARK: - Tanks and sensors

    /// Intent: With two transmitters, each tank's pressure must stay with its
    /// own tank. Mixing them makes the gas look as if it jumps up and down.
    func testEachTankKeepsItsOwnPressure() throws {
        let dive = try parse(SyntheticShearwaterDive(samples: [
            .init(depth: 5, tank1: 1400, tank2: 1300),
            .init(depth: 10, tank1: 1200),
            .init(depth: 5, tank1: 1000, tank2: 900)
        ]))

        let pressures = dive.profile.map { $0.tankPressures.map { ($0.pressure / psiPerUnit).rounded() } }
        XCTAssertEqual(pressures, [[1400, 1300], [1200], [1000, 900]])
        XCTAssertEqual(dive.profile.first?.tankPressures.map(\.tank), [0, 1])

        XCTAssertEqual(dive.tanks.count, 2)
        XCTAssertEqual(dive.tanks.map { (($0.beginPressure ?? 0) / psiPerUnit).rounded() }, [1400, 1300])
        XCTAssertEqual(dive.tanks.map { (($0.endPressure ?? 0) / psiPerUnit).rounded() }, [1000, 900])
    }

    /// Intent: A Shearwater stops sending these the moment it loses the
    /// transmitter or the diver bails out to open circuit. Repeating the last
    /// reading would show a tank pressure nobody measured, as if it were live.
    func testReadingsThatStopAreNotRepeated() throws {
        let dive = try parse(SyntheticShearwaterDive(samples: [
            .init(depth: 20, tank1: 1400, closedCircuit: true, averagePPO2: 120, cells: (119, 120, 121), setpoint: 130),
            .init(depth: 20)
        ], diveMode: 0))

        XCTAssertEqual(dive.profile.count, 2)
        XCTAssertFalse(dive.profile[0].tankPressures.isEmpty)
        XCTAssertFalse(dive.profile[0].ppo2Readings.isEmpty)
        XCTAssertEqual(dive.profile[0].setpoint ?? 0, 1.3, accuracy: 0.001)

        XCTAssertEqual(dive.profile[1].tankPressures, [])
        XCTAssertEqual(dive.profile[1].ppo2Readings, [])
        XCTAssertNil(dive.profile[1].setpoint)
        XCTAssertEqual(dive.profile[1].temperature, 20)
    }

    /// Intent: Shearwater does not say what a tank holds or how big it is.
    /// Those must be absent, not gas number 4,294,967,295 and 0 litres.
    func testUnknownTankDetailsAreNil() throws {
        let dive = try parse(SyntheticShearwaterDive(samples: [.init(depth: 5, tank1: 1400)]))

        let tank = try XCTUnwrap(dive.tanks.first)
        XCTAssertNil(tank.gasMix)
        XCTAssertNil(tank.volume)
        XCTAssertNil(tank.workingPressure)
    }

    func testADiveWithoutTransmittersHasNoTanks() throws {
        let dive = try parse(simpleDive)
        XCTAssertTrue(dive.tanks.isEmpty)
        XCTAssertTrue(dive.profile.allSatisfy { $0.tankPressures.isEmpty })
    }

    /// Intent: A rebreather diver relies on seeing which oxygen cell
    /// disagrees. Every cell must be kept, next to the computer's own figure.
    func testEachOxygenSensorIsKept() throws {
        var rebreather = SyntheticShearwaterDive(samples: [
            .init(depth: 20, closedCircuit: true, averagePPO2: 130, cells: (125, 130, 90), setpoint: 130)
        ])
        rebreather.diveMode = 0
        let dive = try parse(rebreather)

        let point = try XCTUnwrap(dive.profile.first)
        XCTAssertEqual(dive.diveMode, .closedCircuit)
        XCTAssertEqual(point.ppo2Readings.map(\.sensor), [nil, 0, 1, 2])
        for (reading, expected) in zip(point.ppo2Readings, [1.3, 1.25, 1.3, 0.9]) {
            XCTAssertEqual(reading.value, expected, accuracy: 0.0001)
        }
        XCTAssertEqual(point.po2 ?? 0, 1.3, accuracy: 0.0001)
        XCTAssertEqual(point.setpoint ?? 0, 1.3, accuracy: 0.0001)
        XCTAssertEqual(dive.gasMixes.map(\.usage), [.none, .diluent])
    }

    // MARK: - Damaged data

    /// Intent: A dropped connection can cut a dive short anywhere. Every
    /// length must give a dive or an error, never a crash or a read past the
    /// end (checked by running this with the address sanitiser).
    func testEveryTruncationParsesOrThrows() {
        let bytes = simpleDive.bytes
        for length in 0..<bytes.count {
            // A fresh, exactly sized copy, so an overrun is detectable
            let truncated = Array(bytes[0..<length])
            if length < bytes.count - SyntheticShearwaterDive.recordSize {
                XCTAssertThrowsError(try parse(truncated), "\(length) bytes passed as a whole dive")
            } else {
                _ = try? parse(truncated)
            }
        }
    }

    /// Intent: The bytes arrive over the air, so any of them can be wrong.
    func testDamagedBytesParseOrThrow() {
        let bytes = simpleDive.bytes
        for index in bytes.indices {
            for value in [UInt8(0x00), 0x7F, 0xFF] {
                var damaged = bytes
                damaged[index] = value
                guard let dive = try? parse(damaged) else { continue }
                XCTAssertNoThrow(try JSONEncoder().encode(dive), "Byte \(index) set to \(value)")
            }
        }
    }

    /// Intent: The driver refuses a sample that uses a gas the dive does not
    /// have. The dive must fail as a whole rather than end early.
    func testAnImpossibleSampleFailsTheDive() {
        let dive = SyntheticShearwaterDive(samples: [.init(depth: 5), .init(depth: 10, closedCircuit: true)])
        XCTAssertThrowsError(try parse(dive)) {
            guard case GenericParser.ParserError.sampleProcessingFailed(DC_STATUS_DATAFORMAT) = $0 else { return XCTFail("\($0)") }
        }
    }

    func testANegativeSizeIsRejected() {
        XCTAssertThrowsError(try GenericParser.parseDiveData(
            family: .shearwaterPetrel, model: 11, diveNumber: 1,
            diveData: [0], dataSize: -1, fingerprint: nil, context: nil
        ))
    }
}

// MARK: - Missing Field Tests

/// Intent: Computers that do not record a value must not have one invented
/// for them. The Deepblu Cosmiq+ reports far less than a Shearwater.

final class MissingFieldTests: XCTestCase {

    func testFieldsTheComputerDoesNotReportAreNil() throws {
        var bytes = [UInt8](repeating: 0, count: 36)
        bytes[2] = 3 // Gauge mode
        bytes[6] = 0xE7; bytes[7] = 0x07 // 2023
        bytes[8] = 14; bytes[9] = 11
        bytes[26] = 10
        let dive = try GenericParser.parseDiveData(
            family: .deepbluCosmiq, model: 0, diveNumber: 1,
            diveData: bytes, dataSize: bytes.count, fingerprint: nil, context: nil
        )

        XCTAssertEqual(dive.diveMode, .gauge)
        XCTAssertTrue(dive.profile.isEmpty)
        XCTAssertTrue(dive.gasMixes.isEmpty)
        XCTAssertNil(dive.salinity)
        XCTAssertNil(dive.decoModel)
        XCTAssertNil(dive.maxCNS)
        XCTAssertNil(dive.surfaceTemperature)
        XCTAssertNil(dive.location)
    }
}

// MARK: - Dive Date Tests

/// Intent: A computer whose clock was never set can store month 0. Turning
/// that into some other real date would file the dive under the wrong day
/// without anyone noticing.

final class DiveDateTests: XCTestCase {

    /// Parses a Deepblu dive, whose header holds the date as plain numbers.
    private func parse(month: UInt8, day: UInt8, hour: UInt8 = 9, minute: UInt8 = 30) throws -> DiveData {
        var header = [UInt8](repeating: 0, count: 36)
        header[2] = 2
        header.replaceSubrange(6..<12, with: [0xEA, 0x07, day, month, minute, hour]) // 2026
        return try GenericParser.parseDiveData(
            family: .deepbluCosmiq, model: 0, diveNumber: 1,
            diveData: header, dataSize: header.count, fingerprint: nil, context: nil
        )
    }

    func testDatesThatDoNotExistAreRefused() throws {
        XCTAssertNoThrow(try parse(month: 6, day: 14))
        for (month, day) in [(0, 14), (13, 14), (6, 0), (6, 31), (2, 29), (255, 255)] as [(UInt8, UInt8)] {
            XCTAssertThrowsError(try parse(month: month, day: day), "\(day)/\(month)") {
                guard case GenericParser.ParserError.invalidParameters = $0 else { return XCTFail("\($0)") }
            }
        }
        XCTAssertThrowsError(try parse(month: 6, day: 14, hour: 24))
        XCTAssertThrowsError(try parse(month: 6, day: 14, minute: 60))
    }

    /// Intent: A dive computer's clock does not skip an hour when summer time
    /// starts, so a reading inside the skipped hour is a real dive.
    func testTimeSkippedBySummerTimeIsAccepted() throws {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!

        XCTAssertNoThrow(try parse(month: 3, day: 8, hour: 2, minute: 30))
    }
}
