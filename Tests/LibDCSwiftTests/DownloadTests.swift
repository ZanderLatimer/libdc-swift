import XCTest
import Clibdivecomputer
import LibDCBridge
import LibDCBridge.CoreBluetoothManagerProtocol

@testable import LibDCSwift

// MARK: - Fixtures

/// Answers like a Deepblu Cosmiq+ holding the given dives, newest first.
///
/// The replies follow what `deepblu_cosmiq.c` expects, so they prove this
/// package's path from connection to parsed dive, not the driver's
/// understanding of a real computer.
private final class SimulatedDeepblu: MockBLEManager {

    struct Dive {
        var day: UInt8
        /// Absolute pressure at each sample (millibars)
        var pressures: [UInt16]

        /// The 36-byte header and the samples, as the computer stores them.
        var bytes: (header: [UInt8], profile: [UInt8]) {
            var header = [UInt8](repeating: 0, count: 36)
            header[2] = 2 // Scuba
            header[3] = 32 // Oxygen (percentage)
            header.replaceSubrange(4..<6, with: littleEndian(1000)) // Surface pressure
            header.replaceSubrange(6..<8, with: littleEndian(2026))
            header.replaceSubrange(8..<12, with: [day, 6, 30, 9]) // Day, month, minute, hour
            header.replaceSubrange(12..<14, with: littleEndian(2)) // Minutes
            header.replaceSubrange(22..<24, with: littleEndian(pressures.max() ?? 1000))
            header[26] = 20 // Seconds between samples
            return (header, pressures.flatMap { littleEndian(215) + littleEndian($0) }) // 21.5 °C
        }

        var fingerprint: Data { Data(bytes.header[6..<12]) }

        private func littleEndian(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
    }

    private let dives: [Dive]

    /// Data bytes per notification. Above 6, a notification is longer than the
    /// driver's 20-byte buffer.
    private let chunkSize: Int

    /// The dive whose profile is never sent, as if the connection dropped.
    var dropsAtDive: UInt8?

    init(dives: [Dive], chunkSize: Int = 6) {
        self.dives = dives
        self.chunkSize = chunkSize
    }

    override func write(_ data: Data) -> Bool {
        // '#', then command, checksum, length and argument as hex, then newline
        let text = Array(String(decoding: data.dropFirst().dropLast(), as: UTF8.self))
        let bytes = stride(from: 0, to: text.count, by: 2).compactMap { UInt8(String(text[$0..<$0 + 2]), radix: 16) }
        let argument = bytes[3]

        switch bytes[0] {
        case 0x58: reply(0x58, [0x05])
        case 0x5A: reply(0x5A, [0x78, 0x56, 0x34, 0x12, 0, 0])
        case 0x40: reply(0x40, [UInt8(dives.count)])
        case 0x41:
            reply(0x41, [36])
            replyInChunks(0x42, dives[Int(argument) - 1].bytes.header)
        case 0x43:
            if argument == dropsAtDive {
                isConnected = false
                break
            }
            let profile = dives[Int(argument) - 1].bytes.profile
            reply(0x43, [UInt8(profile.count >> 8), UInt8(profile.count & 0xFF)])
            replyInChunks(0x44, profile)
        default: break
        }
        return super.write(data)
    }

    private func reply(_ command: UInt8, _ payload: [UInt8]) {
        let length = UInt8(2 * payload.count)
        let sum = payload.reduce(command &+ length, &+)
        let packet = [command, 0 &- sum, length] + payload
        queuedPackets.append(Data("$\(packet.map { String(format: "%02X", $0) }.joined())\n".utf8))
    }

    private func replyInChunks(_ command: UInt8, _ bytes: [UInt8]) {
        for start in stride(from: 0, to: bytes.count, by: chunkSize) {
            reply(command, Array(bytes[start..<min(start + chunkSize, bytes.count)]))
        }
    }
}

// MARK: - Download Tests

/// Intent: This is the whole job Diver uses the package for: open, download,
/// parse, close. Each part has its own tests; these check they fit together.

final class DownloadTests: XCTestCase {

    private final class Download {
        var dives: [DiveData] = []
        var device: UnsafeMutablePointer<device_data_t>?
    }

    private let newest = SimulatedDeepblu.Dive(day: 14, pressures: [2000, 3000, 2500])
    private let oldest = SimulatedDeepblu.Dive(day: 12, pressures: [1500, 1800])

    override func tearDown() {
        setBLEManager(nil)
        super.tearDown()
    }

    private func download(
        from computer: SimulatedDeepblu,
        passes: Int = 1,
        configure: (UnsafeMutablePointer<device_data_t>) -> Void = { _ in }
    ) throws -> (dives: [DiveData], serial: UInt32, error: DeviceConfiguration.DeviceError?) {
        setBLEManager(computer)
        let device = try DeviceConfiguration.openDevice(
            name: TestDevice.deepbluName, deviceAddress: TestDevice.address, family: DC_FAMILY_NULL, model: 0
        )
        defer { DeviceConfiguration.closeDevice(device) }
        configure(device)

        let download = Download()
        download.device = device
        var status = DC_STATUS_SUCCESS
        for _ in 0..<passes {
            download.dives = []
            status = dc_device_foreach(device.pointee.device, { data, size, fingerprint, fingerprintSize, userdata in
                let download = Unmanaged<Download>.fromOpaque(userdata!).takeUnretainedValue()
                let device = download.device!
                guard let (family, model) = DeviceConfiguration.identity(of: device),
                      let dive = try? GenericParser.parseDiveData(
                    family: family, model: model,
                    diveNumber: download.dives.count + 1,
                    diveData: data!, dataSize: Int(size),
                    fingerprint: Data(bytes: fingerprint!, count: Int(fingerprintSize)),
                    context: device.pointee.context
                ) else { return 0 }
                download.dives.append(dive)
                return 1
            }, Unmanaged.passUnretained(download).toOpaque())
        }
        return (download.dives, device.pointee.devinfo.serial, DeviceConfiguration.DeviceError(status: status))
    }

    func testEveryDiveIsDownloadedAndParsed() throws {
        let computer = SimulatedDeepblu(dives: [newest, oldest])
        let result = try download(from: computer)

        XCTAssertNil(result.error)
        XCTAssertEqual(result.serial, 0x12345678)
        XCTAssertEqual(result.dives.map(\.fingerprint), [newest.fingerprint, oldest.fingerprint])
        XCTAssertEqual(result.dives.map(\.profile.count), [3, 2])

        let dive = try XCTUnwrap(result.dives.first)
        XCTAssertEqual(dive.profile.map(\.time), [20, 40, 60])
        // 2 bar above the surface in salt water
        XCTAssertEqual(dive.maxDepth, 19.9, accuracy: 0.2)
        XCTAssertEqual(dive.profile.first?.temperature ?? 0, 21.5, accuracy: 0.001)
        XCTAssertEqual(computer.closeCount, 1)
    }

    /// Intent: iPhones negotiate long notifications, so one can hold more than
    /// the driver asks for at a time. The dive must come out the same.
    func testLongNotificationsGiveTheSameDives() throws {
        let short = try download(from: SimulatedDeepblu(dives: [newest, oldest]))
        let long = try download(from: SimulatedDeepblu(dives: [newest, oldest], chunkSize: 18))
        XCTAssertNil(long.error)
        XCTAssertEqual(long.dives, short.dives)
    }

    /// Intent: A repeat download should fetch only what is new, or every sync
    /// takes minutes.
    func testDownloadStopsAtTheKnownFingerprint() throws {
        let result = try download(from: SimulatedDeepblu(dives: [newest, oldest])) { device in
            device.pointee.lookup_fingerprint = { _, _, _, size in
                let known = SimulatedDeepblu.Dive(day: 12, pressures: []).fingerprint
                let buffer = malloc(known.count)!.assumingMemoryBound(to: UInt8.self)
                known.copyBytes(to: buffer, count: known.count)
                size!.pointee = known.count
                return buffer
            }
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.dives.map(\.fingerprint), [newest.fingerprint])
    }

    /// Intent: "Download everything again" has no fingerprint to stop at. One
    /// left over from an earlier download would end it early, with older dives
    /// missing and nothing to say so.
    func testSecondDownloadDoesNotStopAtAnEarlierFingerprint() throws {
        for refused in [false, true] {
            var calls = (count: 0, refused: refused)
            let result = try withUnsafeMutablePointer(to: &calls) { calls in
                try download(from: SimulatedDeepblu(dives: [newest, oldest]), passes: 2) { device in
                    device.pointee.fingerprint_context = UnsafeMutableRawPointer(calls)
                    device.pointee.lookup_fingerprint = { context, _, _, size in
                        let calls = context!.assumingMemoryBound(to: (count: Int, refused: Bool).self)
                        calls.pointee.count += 1
                        guard calls.pointee.count == 1 || calls.pointee.refused else { return nil }
                        // The second is one byte long, which the driver refuses
                        let known = SimulatedDeepblu.Dive(day: 12, pressures: []).fingerprint
                            .prefix(calls.pointee.count == 1 ? 6 : 1)
                        let buffer = malloc(known.count)!.assumingMemoryBound(to: UInt8.self)
                        known.copyBytes(to: buffer, count: known.count)
                        size!.pointee = known.count
                        return buffer
                    }
                }
            }
            XCTAssertEqual(calls.count, 2)
            XCTAssertEqual(result.dives.map(\.fingerprint), [newest.fingerprint, oldest.fingerprint], "refused: \(refused)")
        }
    }

    /// Intent: The diver walking out of range must not cost them the dives
    /// already received, and must not look like a finished download.
    func testDroppedConnectionKeepsEarlierDivesAndReportsTheFailure() throws {
        let computer = SimulatedDeepblu(dives: [newest, oldest])
        computer.dropsAtDive = 2
        let result = try download(from: computer)
        XCTAssertEqual(result.error, .io)
        XCTAssertEqual(result.dives.map(\.fingerprint), [newest.fingerprint])
        XCTAssertEqual(computer.closeCount, 1)
    }
}
