import XCTest
import Clibdivecomputer

@testable import LibDCSwift

// MARK: - Driver Fixture Tests

/// Intent: The drivers are third-party code that gets updated. These tests
/// record what every driver makes of a fixed set of inputs, so an update that
/// changes how any dive is read shows exactly which one.
///
/// The inputs in `Tests/Fixtures` were found by the fuzzer in `Tools/Fuzz`,
/// which kept the smallest set that reaches the most of each driver. They are
/// not real dives, and the expected results are what the drivers do today, not
/// proof that it is right. When a change is intended, run the tests with
/// `UPDATE_FIXTURES=1` and review the difference in `expected.txt`.

final class DriverFixtureTests: XCTestCase {

    private static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")

    private struct Input {
        let family: DeviceConfiguration.DeviceFamily
        let index: Int
        let model: UInt32
        var bytes: [UInt8]
    }

    private var savedTimeZone: TimeZone?

    override func setUp() {
        super.setUp()
        // Most dives are in local time, which must not depend on the machine
        savedTimeZone = NSTimeZone.default
        NSTimeZone.default = TimeZone(secondsFromGMT: 0)!
        setenv("TZ", "UTC0", 1)
        tzset()
    }

    override func tearDown() {
        NSTimeZone.default = savedTimeZone!
        unsetenv("TZ")
        tzset()
        super.tearDown()
    }

    /// Each file is a list of inputs: model, length, then the bytes.
    private func inputs() throws -> [Input] {
        try DeviceConfiguration.DeviceFamily.allCases.flatMap { family in
            let data = try Data(contentsOf: Self.directory.appendingPathComponent("\(family.rawValue).bin"))
            var inputs: [Input] = []
            var offset = 0
            func number() -> UInt32 {
                defer { offset += 4 }
                return data[offset..<offset + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }
            }
            while offset < data.count {
                let model = number()
                let length = Int(number())
                inputs.append(Input(family: family, index: inputs.count, model: model,
                                    bytes: Array(data[offset..<offset + length])))
                offset += length
            }
            return inputs
        }
    }

    private func parse(_ input: Input) throws -> DiveData {
        try GenericParser.parseDiveData(
            family: input.family, model: input.model, diveNumber: 1,
            diveData: input.bytes, dataSize: input.bytes.count, fingerprint: nil, context: nil
        )
    }

    /// One line: the figures worth reading in a difference, then a checksum of
    /// the whole dive.
    private func summary(of input: Input) throws -> String {
        let name = "\(input.family.rawValue)/\(input.index) model \(input.model)"
        do {
            let dive = try parse(input)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let checksum = try encoder.encode(dive).reduce(UInt64(0xCBF2_9CE4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
            return "\(name): \(dive.profile.count) points, \(dive.maxDepth) m, \(dive.divetime) s, "
                + "\(dive.gasMixes.count) gases, \(dive.tanks.count) tanks, \(String(checksum, radix: 16))"
        } catch let error as GenericParser.ParserError {
            return "\(name): \(error)"
        }
    }

    func testEveryDriverStillReadsItsInputsTheSameWay() throws {
        let lines = try inputs().map(summary)
        let file = Self.directory.appendingPathComponent("expected.txt")
        if ProcessInfo.processInfo.environment["UPDATE_FIXTURES"] != nil {
            try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        let expected = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, expected.count)
        for (line, expected) in zip(lines, expected) where line != expected {
            XCTFail("Expected \(expected)\nbut got  \(line)")
        }
    }

    /// Intent: Diver stores dives as they arrive. One that cannot be written as
    /// JSON, or whose gas fractions make no sense, is worse than an error.
    func testEveryParsedDiveCanBeStoredAndReadBack() throws {
        var parsed = Set<DeviceConfiguration.DeviceFamily>()
        for input in try inputs() {
            guard let dive = try? parse(input) else { continue }
            parsed.insert(input.family)
            do {
                let stored = try JSONEncoder().encode(dive)
                XCTAssertEqual(try JSONDecoder().decode(DiveData.self, from: stored), dive)
            } catch {
                XCTFail("\(input.family.rawValue)/\(input.index): \(error)")
            }
        }
        XCTAssertEqual(parsed, Set(DeviceConfiguration.DeviceFamily.allCases), "Every family has an input that parses")
    }

    /// Intent: A lost connection can end a dive anywhere. No driver may read
    /// beyond what arrived. The result does not matter, only that the address
    /// sanitiser finds nothing.
    func testNoDriverReadsPastTheEndOfAShortenedDive() throws {
        for input in try inputs() {
            for length in stride(from: 0, to: input.bytes.count, by: max(1, input.bytes.count / 64)) {
                var shortened = input
                // An array of exactly this size, so that reading past it shows
                shortened.bytes = Array(input.bytes[..<length])
                _ = try? parse(shortened)
            }
        }
    }
}
