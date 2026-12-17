import XCTest
import Clibdivecomputer

@testable import LibDCSwift

// MARK: - Family Parsing Tests

/// Intent: Every manufacturer stores dives differently: in records, in text, or
/// in a format that describes itself. Each test here builds a small dive in one
/// of those formats and checks that the values put in come back out.
///
/// The layouts follow what each driver reads, so they check the path and the
/// units, not that the driver understands a real computer.

final class FamilyParsingTests: XCTestCase {

    private func parse(_ bytes: [UInt8], _ family: DeviceConfiguration.DeviceFamily, model: UInt32) throws -> DiveData {
        try GenericParser.parseDiveData(
            family: family, model: model, diveNumber: 1,
            diveData: bytes, dataSize: bytes.count, fingerprint: nil, context: nil
        )
    }

    /// The date read off the computer's clock, in this device's time zone.
    private func clock(_ date: Date) -> DateComponents {
        Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    // MARK: - Suunto

    /// A dive in Suunto's format, in which entries describe the values that
    /// follow: a path, a format, and the number later values refer to.
    private struct SuuntoDive {
        var bytes: [UInt8] = littleEndian(UInt32(1_700_000_000)) + Array("SBEM".utf8) + [0, 0, 0, 0]

        mutating func describe(_ type: UInt16, _ path: String, _ format: String? = nil) {
            let text = (path.first!.isNumber ? "<GRP>" : "<PTH>") + path + (format.map { "\n<FRM>\($0)" } ?? "")
            let entry = littleEndian(type) + Array(text.utf8) + [0]
            bytes += [0, UInt8(entry.count)] + entry
        }

        mutating func add(_ type: UInt8, _ value: [UInt8]) {
            bytes += [type, UInt8(value.count)] + value
        }
    }

    private func suuntoDive(tankSize: Float = 0.012) -> [UInt8] {
        let header = "sml.DeviceLog.Header."
        let gases = header + "Diving.Gases"
        let sample = "sml.DeviceLog.Samples"
        var dive = SuuntoDive()
        dive.describe(1, header + "Depth.Max", "float32")
        dive.add(1, littleEndian(Float(30.5).bitPattern))
        dive.describe(2, header + "Diving.SurfacePressure", "uint32")
        dive.add(2, littleEndian(UInt32(101_300)))
        dive.describe(3, header + "Diving.DiveMode", "utf8")
        dive.add(3, Array("Nitrox\0".utf8))
        dive.describe(4, header + "Diving.Algorithm", "utf8")
        dive.add(4, Array("Suunto Fused RGBM\0".utf8))
        dive.describe(5, header + "Diving.Conservatism", "int8")
        dive.add(5, [0xFF])
        dive.describe(10, gases + "+Gas.State", "enum:0=Off,1=Primary,3=Diluent,4=Oxygen")
        dive.describe(11, gases + ".Gas.Oxygen", "uint8")
        dive.describe(12, gases + ".Gas.Helium", "uint8")
        dive.describe(13, gases + ".Gas.TankSize", "float32")
        dive.add(10, [1])
        dive.add(11, [32])
        dive.add(12, [0])
        dive.add(13, littleEndian(tankSize.bitPattern))
        dive.add(10, [4])
        dive.add(11, [100])
        dive.describe(20, sample + "+Sample.Time", "uint16")
        dive.describe(21, sample + ".Sample.Depth", "uint16")
        dive.describe(22, sample + ".Sample.Temperature", "int16")
        dive.describe(23, sample + ".Sample.NoDecTime", "int16")
        dive.describe(24, sample + ".Sample.Cylinders+Cylinder.GasNumber", "uint8")
        dive.describe(25, sample + ".Sample.Cylinders.Cylinder.Pressure", "uint16")
        dive.describe(30, "20,21,22,23")
        dive.describe(31, "24,25")
        for (depth, temperature, limit, pressure) in [(1000, 185, 3000, 20_000), (2050, -5, 600, 18_050)] {
            dive.add(30, littleEndian(UInt16(10_000)) + littleEndian(UInt16(depth))
                + littleEndian(UInt16(bitPattern: Int16(temperature))) + littleEndian(UInt16(limit)))
            dive.add(31, [1] + littleEndian(UInt16(pressure)))
        }
        return dive.bytes
    }

    func testSuunto() throws {
        let dive = try parse(suuntoDive(), .suuntoEonSteel, model: 0)

        XCTAssertEqual(clock(dive.datetime), DateComponents(year: 2023, month: 11, day: 14, hour: 22, minute: 13))
        XCTAssertEqual(dive.maxDepth, 30.5, accuracy: 0.001)
        XCTAssertEqual(dive.divetime, 20)
        XCTAssertEqual(dive.atmospheric ?? 0, 1.013, accuracy: 0.0001)
        XCTAssertEqual(dive.diveMode, .openCircuit)
        XCTAssertEqual(dive.decoModel, .init(type: .rgbm, conservatism: -1))
        XCTAssertEqual(dive.gasMixes.map(\.oxygen), [0.32, 1])
        XCTAssertEqual(dive.gasMixes.map(\.usage), [.none, .oxygen])
        XCTAssertEqual(dive.tanks.map(\.gasMix), [0, 1])

        XCTAssertEqual(dive.profile.map(\.time), [10, 20])
        XCTAssertEqual(dive.profile.map(\.depth), [10, 20.5])
        XCTAssertEqual(dive.profile.map(\.temperature), [18.5, -0.5])
        XCTAssertEqual(dive.profile.map(\.ndl), [3000, 600])
        XCTAssertEqual(dive.profile.map(\.tankPressures), [[.init(tank: 0, pressure: 200)], [.init(tank: 0, pressure: 180.5)]])
    }

    /// Intent: Suunto sends some figures as floating point, which can hold
    /// infinity. A dive with one cannot be written as JSON, so Diver could not
    /// store it.
    func testImpossibleTankSizesAreNotReported() throws {
        for size in [Float.infinity, .nan] {
            let dive = try parse(suuntoDive(tankSize: size), .suuntoEonSteel, model: 0)
            XCTAssertNil(dive.tanks.first?.volume)
            XCTAssertNoThrow(try JSONEncoder().encode(dive))
        }
    }

    // MARK: - Oceans

    func testOceans() throws {
        let text = """
        divelog v1,10s/sample
        dive 7,0,32,1700000000
        150,20,0
        1850,18,32
        500,19,0
        continue 300,20
        enddive 1850,600
        endlog

        """
        let dive = try parse(Array(text.utf8), .oceansS1, model: 0)

        XCTAssertEqual(clock(dive.datetime), DateComponents(year: 2023, month: 11, day: 14, hour: 22, minute: 13))
        XCTAssertEqual(dive.maxDepth, 18.5)
        XCTAssertEqual(dive.divetime, 600)
        XCTAssertEqual(dive.diveMode, .openCircuit)
        XCTAssertEqual(dive.gasMixes.map(\.oxygen), [0.32])
        XCTAssertEqual(dive.profile.map(\.time), [10, 20, 30, 40, 50, 60])
        // 20 seconds at the surface, then down again
        XCTAssertEqual(dive.profile.map(\.depth), [1.5, 18.5, 5, 0, 0, 3])
        XCTAssertEqual(dive.profile.prefix(3).map(\.temperature), [20, 18, 19])
        XCTAssertEqual(dive.profile.prefix(3).map(\.decoStop), [nil, 0, nil])
    }

    /// Intent: One damaged line can ask for thousands of millions of surface
    /// points. Keeping them would use all the phone's memory, so the dive must
    /// be refused.
    func testARunawayDiveIsRefused() {
        let text = "divelog v1,1s/sample\ndive 1,0,32,1700000000\n150,20,0\ncontinue 300,3000000\nenddive 1850,600\nendlog\n"
        XCTAssertThrowsError(try parse(Array(text.utf8), .oceansS1, model: 0)) {
            guard case GenericParser.ParserError.sampleProcessingFailed = $0 else { return XCTFail("\($0)") }
        }
    }

    // MARK: - Divesoft

    /// A 16-byte record: its kind, time and identifier, then its content.
    private func divesoftRecord(_ kind: UInt32, _ identifier: UInt32, at seconds: UInt32 = 0, _ content: [UInt8]) -> [UInt8] {
        let record = littleEndian(kind | seconds << 4 | identifier << 21) + content
        return record + [UInt8](repeating: 0, count: 16 - record.count)
    }

    func testDivesoft() throws {
        var header = [UInt8](repeating: 0, count: 64)
        header.replaceSubrange(0..<4, with: Array("DiVE".utf8))
        header.replaceSubrange(8..<12, with: littleEndian(UInt32(1_700_000_000 - 946_684_800)))
        header.replaceSubrange(12..<16, with: littleEndian(UInt32(1800)))
        header[18] = 1 // Open circuit
        header.replaceSubrange(24..<26, with: littleEndian(UInt16(155)))
        header.replaceSubrange(28..<30, with: littleEndian(UInt16(3050)))
        header.replaceSubrange(32..<34, with: littleEndian(UInt16(10_130)))
        header.replaceSubrange(38..<40, with: littleEndian(UInt16(1525)))
        header.replaceSubrange(40..<42, with: littleEndian(UInt16(120))) // Minutes ahead of GMT
        header.replaceSubrange(4..<6, with: littleEndian(reflectedCRC(header[6...])))

        func point(_ depth: UInt16, at seconds: UInt32, temperature: UInt32, limit: UInt32) -> [UInt8] {
            divesoftRecord(0, 0, at: seconds, littleEndian(depth) + littleEndian(UInt16(0)) + littleEndian(limit | temperature << 20))
        }
        var bytes = header
        bytes += divesoftRecord(6, 4, littleEndian(UInt16(0x02)) + [0, 0, 30, 80]) // Sea water, gradient factors
        bytes += divesoftRecord(6, 7, [32, 0] + littleEndian(UInt16(1200)) + littleEndian(UInt16(232)) + [5, 0])
        bytes += point(1000, at: 10, temperature: 200, limit: 60)
        bytes += divesoftRecord(7, 7, at: 10, [0, 0, 0, 0, 0, 100]) // Tank 5, in units of 2 bar
        bytes += divesoftRecord(1, 0, at: 10, littleEndian(UInt16(26))) // Bookmark
        bytes += point(3050, at: 20, temperature: 155, limit: 12)
        bytes += divesoftRecord(7, 7, at: 20, [0, 0, 0, 0, 0, 90])

        let dive = try parse(bytes, .divesoftFreedom, model: 19)
        XCTAssertEqual(dive.datetime, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(dive.timeZoneOffset, 7200)
        XCTAssertEqual(dive.maxDepth, 30.5)
        XCTAssertEqual(dive.avgDepth, 15.25)
        XCTAssertEqual(dive.divetime, 1800)
        XCTAssertEqual(dive.minTemperature, 15.5)
        XCTAssertEqual(dive.salinity, .init(water: .salt, density: 1028))
        XCTAssertEqual(dive.decoModel, .init(type: .buhlmann, conservatism: 0, gfLow: 30, gfHigh: 80))
        XCTAssertEqual(dive.gasMixes.map(\.oxygen), [0.32])
        XCTAssertEqual(dive.tanks.count, 1)

        // The settings come first, at the surface
        XCTAssertEqual(dive.profile.map(\.time), [0, 10, 20])
        XCTAssertEqual(dive.profile.map(\.depth), [0, 10, 30.5])
        XCTAssertEqual(dive.profile.map(\.temperature), [nil, 20, 15.5])
        XCTAssertEqual(dive.profile.map(\.ndl), [nil, 3600, 720])
        XCTAssertEqual(dive.profile.map(\.tankPressures), [[], [.init(tank: 0, pressure: 200)], [.init(tank: 0, pressure: 180)]])
        XCTAssertEqual(dive.profile.map { $0.events.map(\.kind) }, [[], [.bookmark], []])
    }

    /// Intent: The setpoint comes from the record that changed it, and a heading
    /// only from where the diver marked one. Another type of sample holds the
    /// way the computer was turned, which is not a heading the diver set.
    func testDivesoftSetpointAndHeading() throws {
        var header = [UInt8](repeating: 0, count: 64)
        header.replaceSubrange(0..<4, with: Array("DiVE".utf8))
        header[6] = 90 // Where an earlier version of the driver looked
        header.replaceSubrange(4..<6, with: littleEndian(reflectedCRC(header[6...])))

        var bytes = header + divesoftRecord(0, 0, at: 10, littleEndian(UInt16(1000)))
        bytes += divesoftRecord(1, 0, at: 10, [1, 0, 130]) // Manual setpoint
        bytes += divesoftRecord(0, 1, at: 20, littleEndian(UInt16(1200)) + [0, 0] + littleEndian(UInt32(45)))
        bytes += divesoftRecord(1, 0, at: 20, [55, 0, 0, 0] + littleEndian(UInt16(270))) // Marked heading
        bytes += divesoftRecord(0, 1, at: 30, littleEndian(UInt16(1100)) + [0, 0] + littleEndian(UInt32(60)))

        let dive = try parse(bytes, .divesoftFreedom, model: 10)
        XCTAssertEqual(dive.profile.map(\.depth), [10, 12, 11])
        XCTAssertEqual(dive.profile.first?.setpoint, 1.3)
        XCTAssertEqual(dive.profile.map(\.bearing), [nil, 270, nil])
    }

    private func reflectedCRC(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        bytes.reduce(0xFFFF) { crc, byte in
            (0..<8).reduce(crc ^ UInt16(byte)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xA001 : value >> 1 }
        }
    }

    // MARK: - Halcyon

    func testHalcyon() throws {
        var header: [UInt8] = [0x01, 64] + [UInt8](repeating: 0, count: 62)
        header[10] = 10 // Seconds between samples
        header[14] = 2 // Hours ahead of GMT
        header.replaceSubrange(16..<18, with: littleEndian(UInt16(1013)))
        header.replaceSubrange(24..<28, with: littleEndian(UInt32(1_700_000_000 - 1_609_459_200)))
        var footer: [UInt8] = [0x0C, 16] + [UInt8](repeating: 0, count: 14)
        footer.replaceSubrange(8..<12, with: littleEndian(UInt32(1_700_000_000 - 1_609_459_200 + 1500)))

        func tank(_ pressure: UInt16) -> [UInt8] { [0x06, 12, 1, 0, 0, 0] + littleEndian(pressure) + [0x34, 0x12, 0, 0] }
        func depth(_ depth: UInt16) -> [UInt8] { [0x03, 4] + littleEndian(depth) }
        func temperature(_ temperature: UInt16) -> [UInt8] { [0x04, 4] + littleEndian(temperature) }
        func limit(_ minutes: UInt8, cns: UInt8) -> [UInt8] { [0x0A, 16, minutes, 0, cns] + [UInt8](repeating: 0, count: 11) }

        var bytes: [UInt8] = [0x0F, 4, 1, 9] + header + [0x0B, 4, 30, 70]
        bytes += depth(1000) + temperature(205) + [0x02, 4, 32, 0] + tank(2000) + limit(60, cns: 1)
        bytes += depth(2050) + temperature(180) + tank(1805) + limit(20, cns: 3)
        bytes += footer

        let dive = try parse(bytes, .halcyonSymbios, model: 1)
        XCTAssertEqual(dive.datetime, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(dive.timeZoneOffset, 7200)
        XCTAssertEqual(dive.maxDepth, 20.5)
        XCTAssertEqual(dive.divetime, 1500)
        XCTAssertEqual(dive.atmospheric, 1.013)
        XCTAssertEqual(dive.decoModel, .init(type: .buhlmann, conservatism: 0, gfLow: 30, gfHigh: 70))
        XCTAssertEqual(dive.gasMixes.map(\.oxygen), [0.32])
        XCTAssertEqual(dive.tanks.map(\.beginPressure), [200])
        XCTAssertEqual(dive.tanks.map(\.endPressure), [180.5])

        XCTAssertEqual(dive.profile.map(\.depth), [10, 20.5])
        XCTAssertEqual(dive.profile.map(\.temperature), [20.5, 18])
        XCTAssertEqual(dive.profile.map(\.ndl), [3600, 1200])
        XCTAssertEqual(dive.profile.map(\.tankPressures), [[.init(tank: 0, pressure: 200)], [.init(tank: 0, pressure: 180.5)]])
        XCTAssertEqual(dive.maxCNS ?? 0, 3, accuracy: 0.0001)
    }

    /// Intent: A rebreather dive with a fixed setpoint is still a rebreather
    /// dive, and the minutes the computer waits at the surface before it ends a
    /// dive are not part of it.
    func testHalcyonDiveModeTimeAndHeading() throws {
        let modes: [(UInt8, DiveData.DiveMode)] = [
            (0, .openCircuit), (1, .closedCircuit), (2, .closedCircuit), (3, .openCircuit), (4, .gauge)
        ]
        for (mode, expected) in modes {
            var bytes = halcyonDive(seconds: 1500, surfaceMinutes: 5, mode: mode)
            bytes.insert(contentsOf: [0x03, 4, 100, 0, 0x0E, 4] + littleEndian(UInt16(270)), at: 64)
            let dive = try parse(bytes, .halcyonSymbios, model: 1)
            XCTAssertEqual(dive.diveMode, expected)
            XCTAssertEqual(dive.divetime, 1200)
            XCTAssertEqual(dive.profile.map(\.bearing), [270])
        }
    }

    /// Intent: The driver has room for 10 tanks. One more must refuse the dive,
    /// not write over other memory.
    func testHalcyonWithTooManyTanksIsRefused() throws {
        func dive(tanks: UInt8) -> [UInt8] {
            let records = (0..<tanks).flatMap { (tank: UInt8) -> [UInt8] in
                [0x06, 12, 1, 0, 0, 0] + littleEndian(UInt16(2000)) + [tank + 1, 0, 0, 0]
            }
            var bytes = halcyonDive(seconds: 600)
            bytes.insert(contentsOf: [0x03, 4, 100, 0] + records, at: 64)
            return bytes
        }
        XCTAssertEqual(try parse(dive(tanks: 10), .halcyonSymbios, model: 1).tanks.count, 10)
        XCTAssertThrowsError(try parse(dive(tanks: 11), .halcyonSymbios, model: 1))
    }

    /// The first and last records of a Halcyon dive, 64 and 16 bytes.
    private func halcyonDive(seconds: UInt32, surfaceMinutes: UInt16 = 0, mode: UInt8 = 0) -> [UInt8] {
        var header: [UInt8] = [0x01, 64] + [UInt8](repeating: 0, count: 62)
        header[10] = 10
        header[13] = mode
        header.replaceSubrange(22..<24, with: littleEndian(surfaceMinutes))
        header.replaceSubrange(24..<28, with: littleEndian(UInt32(90_000_000)))
        var footer: [UInt8] = [0x0C, 16] + [UInt8](repeating: 0, count: 14)
        footer.replaceSubrange(8..<12, with: littleEndian(90_000_000 + seconds))
        return header + footer
    }

    // MARK: - Ratio

    /// Intent: Since firmware 5.2.11, a Ratio marks its samples with details of
    /// the transmitter. Taking those marks for another kind of record loses the
    /// whole profile.
    func testRatioWithNewAndOldFirmware() throws {
        func dive(firmware: UInt32, marks: UInt16, pressure: UInt8) -> [UInt8] {
            var header = [UInt8](repeating: 0, count: 0x36)
            header.replaceSubrange(1..<3, with: littleEndian(UInt16(2)))
            header.replaceSubrange(7..<11, with: littleEndian(UInt32(1_700_000_000 - 1_199_145_600)))
            header.replaceSubrange(0x2A..<0x2E, with: littleEndian(firmware))
            header[48] = 30 // UTC
            let samples = [(10, 100), (20, 185)].flatMap { (seconds: UInt32, depth: UInt16) -> [UInt8] in
                var sample = [UInt8](repeating: 0, count: 0x40)
                sample.replaceSubrange(2..<6, with: littleEndian(seconds))
                sample.replaceSubrange(6..<8, with: littleEndian(depth))
                sample.replaceSubrange(8..<10, with: littleEndian(UInt16(205)))
                sample[10] = 32
                sample[49] = pressure
                sample.replaceSubrange(52..<54, with: littleEndian(marks))
                return sample
            }
            return header + samples
        }
        // A pressure over 255 bar does not fit in its byte, so one mark adds 256
        for (firmware, marks, pressure, expected): (UInt32, UInt16, UInt8, Double) in [
            (40_001_000, 0, 200, 200), (50_211_000, 0x8003, 200, 200), (50_211_000, 0x8023, 24, 280)
        ] {
            let dive = try parse(dive(firmware: firmware, marks: marks, pressure: pressure), .diveSystem, model: 0x61)
            XCTAssertEqual(dive.datetime, Date(timeIntervalSince1970: 1_700_000_000))
            XCTAssertEqual(dive.profile.map(\.depth), [10, 18.5])
            XCTAssertEqual(dive.profile.map(\.temperature), [20.5, 20.5])
            XCTAssertEqual(dive.gasMixes.map(\.oxygen), [0.32])
            XCTAssertEqual(dive.profile.map { $0.tankPressures.map(\.pressure) }, [[expected], [expected]])
        }
    }

    // MARK: - Cressi

    func testCressi() throws {
        // Identity (firmware 100, format 3), then the log entry
        let identity: [UInt8] = [0, 0, 0, 0, 0] + littleEndian(UInt16(100)) + [0, 0] + littleEndian(UInt16(3))
        let entry = [UInt8](repeating: 0, count: 15)

        var header = [UInt8](repeating: 0, count: 92)
        header.replaceSubrange(10..<12, with: littleEndian(UInt16(4))) // Number of values
        header.replaceSubrange(12..<18, with: littleEndian(UInt16(2025)) + [6, 14, 9, 30])
        header.replaceSubrange(20..<22, with: littleEndian(UInt16(600)))
        header[27] = 32 // Oxygen of the first gas
        header.replaceSubrange(30..<32, with: littleEndian(UInt16(1013)))
        header.replaceSubrange(73..<75, with: littleEndian(UInt16(185)))
        header.replaceSubrange(75..<77, with: littleEndian(UInt16(95)))
        header.replaceSubrange(77..<79, with: littleEndian(UInt16(172)))
        header.replaceSubrange(90..<92, with: littleEndian(crc(header[..<90])))

        // The lowest two bits say what each value is: 0 a depth, 3 a temperature
        let values: [UInt16] = [215 << 2 | 3, 100 << 2, 172 << 2 | 3, 185 << 2]
        let bytes = [UInt8(identity.count), UInt8(entry.count)] + identity + entry + header + values.flatMap(littleEndian)

        let dive = try parse(bytes, .cressiGoa, model: 2)
        XCTAssertEqual(clock(dive.datetime), DateComponents(year: 2025, month: 6, day: 14, hour: 9, minute: 30))
        XCTAssertEqual(dive.maxDepth, 18.5)
        XCTAssertEqual(dive.avgDepth, 9.5)
        XCTAssertEqual(dive.divetime, 600)
        XCTAssertEqual(dive.atmospheric, 1.013)
        XCTAssertEqual(dive.minTemperature, 17.2)
        XCTAssertEqual(dive.gasMixes.map(\.oxygen), [0.32])
        XCTAssertEqual(dive.profile.map(\.time), [5, 10])
        XCTAssertEqual(dive.profile.map(\.depth), [10, 18.5])
        XCTAssertEqual(dive.profile.map(\.temperature), [21.5, 17.2])
    }

    private func crc(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        bytes.reduce(0xFFFF) { crc, byte in
            (0..<8).reduce(crc ^ UInt16(byte) << 8) { value, _ in value & 0x8000 != 0 ? value << 1 ^ 0x1021 : value << 1 }
        }
    }

    // MARK: - Dives too short to read

    /// Intent: Some drivers read the date without checking that the dive is long
    /// enough to hold one. Reading past the end gives a made-up date at best.
    /// Run with the address sanitiser, this shows the read itself.
    func testDivesTooShortToHoldADateAreRefused() {
        for model in DeviceConfiguration.supportedModels {
            let isOceanic = model.family == .oceanicAtom2 || model.family == .pelagicI330R
            for length in 0..<(isOceanic ? 16 : 1) {
                XCTAssertThrowsError(try parse([UInt8](repeating: 1, count: length), model.family, model: model.modelID)) {
                    guard case GenericParser.ParserError.parserCreationFailed(DC_STATUS_DATAFORMAT) = $0 else {
                        return XCTFail("\(model.name), \(length) bytes: \($0)")
                    }
                }
            }
        }
    }
}

private func littleEndian<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian, Array.init)
}
