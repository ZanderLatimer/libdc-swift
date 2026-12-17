import XCTest
import Clibdivecomputer
import LibDCBridge
import LibDCBridge.CoreBluetoothManagerProtocol

@testable import LibDCSwift

// MARK: - Fixtures

/// Devices used to drive real libdivecomputer drivers against `MockBLEManager`.
enum TestDevice {
    /// Deepblu Cosmiq+: opens and closes without sending anything or sleeping.
    static let deepbluName = "COSMIQ"
    static let deepbluFamily = DC_FAMILY_DEEPBLU_COSMIQ
    static let deepbluModel: UInt32 = 0

    /// Shearwater Petrel 2: opens without I/O (after a 300 ms settle), and
    /// sends a shutdown command on close without waiting for a reply.
    static let shearwaterName = "Petrel"
    static let shearwaterFamily = DC_FAMILY_SHEARWATER_PETREL
    static let shearwaterModel: UInt32 = 3

    /// Mares Genius: requests the firmware version while opening, so an
    /// unanswered request fails the open after the connection is made.
    static let maresFamily = DC_FAMILY_MARES_ICONHD
    static let maresModel: UInt32 = 0x1C

    /// The model string libdivecomputer reports for Deepblu Cosmiq+.
    static let deepbluModelString = "Deepblu Cosmiq+"

    /// Recognised by name as a Mares Genius.
    static let maresName = "Mares Genius"

    /// A model number no Deepblu descriptor has, so a stored configuration
    /// using it fails before connecting.
    static let missingModel: UInt32 = 0xFFFF

    /// A name no pattern matches.
    static let unknownName = "XYZZY_9876"

    /// Shearwater's shutdown request, as it appears unescaped on the wire.
    static let shearwaterShutdown: [UInt8] = [0x2E, 0x90, 0x20, 0x00]

    static let address = "00000000-0000-0000-0000-000000000000"
}

// MARK: - Device Error Tests

/// Intent: Diver shows the user why a dive computer could not be opened, and
/// the reasons call for different messages — "not a supported computer" versus
/// "the connection dropped". Every libdivecomputer failure must therefore map
/// to its own case, success must never be reported as an error, and a status
/// this package does not know must still surface rather than be misreported.

final class DeviceErrorTests: XCTestCase {

    func testEveryFailureStatusMapsToItsCase() {
        let table: [(dc_status_t, DeviceConfiguration.DeviceError)] = [
            (DC_STATUS_UNSUPPORTED, .unsupported),
            (DC_STATUS_INVALIDARGS, .invalidArguments),
            (DC_STATUS_NOMEMORY, .outOfMemory),
            (DC_STATUS_NODEVICE, .noDevice),
            (DC_STATUS_NOACCESS, .noAccess),
            (DC_STATUS_IO, .io),
            (DC_STATUS_TIMEOUT, .timeout),
            (DC_STATUS_PROTOCOL, .protocolError),
            (DC_STATUS_DATAFORMAT, .dataFormat),
            (DC_STATUS_CANCELLED, .cancelled),
        ]

        for (status, expected) in table {
            XCTAssertEqual(DeviceConfiguration.DeviceError(status: status), expected,
                           "Status \(status.rawValue) should map to \(expected)")
        }
    }

    func testSuccessIsNotAnError() {
        XCTAssertNil(DeviceConfiguration.DeviceError(status: DC_STATUS_SUCCESS))
    }

    func testDoneIsNotAnError() {
        XCTAssertNil(DeviceConfiguration.DeviceError(status: DC_STATUS_DONE))
    }

    func testUnrecognisedStatusKeepsItsRawValue() {
        XCTAssertEqual(DeviceConfiguration.DeviceError(status: dc_status_t(rawValue: -99)), .other(-99))
    }
}

// MARK: - Device Open Tests

/// Intent: `openDevice` is the first thing Diver calls after pairing, and its
/// error is what the user sees when it fails. The error must name the real
/// cause — in particular, a dropped connection must not be reported as an
/// unsupported device just because a fallback step failed afterwards. A
/// stored family and model, which Diver saves after the first successful
/// pairing, must be honoured for every model, including those numbered 0.
/// And a failure part-way through must close the BLE connection it opened.

final class DeviceOpenTests: XCTestCase {

    private var manager: MockBLEManager!

    override func setUp() {
        super.setUp()
        manager = MockBLEManager()
        setBLEManager(manager)
    }

    override func tearDown() {
        setBLEManager(nil)
        manager = nil
        super.tearDown()
    }

    private func open(name: String, family: dc_family_t = DC_FAMILY_NULL, model: UInt32 = 0) throws
        -> UnsafeMutablePointer<device_data_t> {
        try DeviceConfiguration.openDevice(name: name, deviceAddress: TestDevice.address,
                                           family: family, model: model)
    }

    /// Asserts that `body` throws exactly `expected`.
    private func assertThrows(_ expected: DeviceConfiguration.DeviceError,
                              file: StaticString = #filePath, line: UInt = #line,
                              _ body: () throws -> UnsafeMutablePointer<device_data_t>) {
        do {
            let device = try body()
            DeviceConfiguration.closeDevice(device)
            XCTFail("Expected \(expected), but the device opened", file: file, line: line)
        } catch let error as DeviceConfiguration.DeviceError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("Expected DeviceError, got \(error)", file: file, line: line)
        }
    }

    func testRecognisedNameOpens() throws {
        let device = try open(name: TestDevice.deepbluName)

        XCTAssertEqual(String(cString: device.pointee.model), TestDevice.deepbluModelString,
                       "The name should select the Deepblu descriptor")
        DeviceConfiguration.closeDevice(device)
    }

    /// The name is unrecognised, so only the stored configuration can open it.
    func testStoredFamilyAndModelOpens() throws {
        let device = try open(name: TestDevice.unknownName,
                              family: TestDevice.shearwaterFamily, model: TestDevice.shearwaterModel)

        DeviceConfiguration.closeDevice(device)
    }

    /// Several supported devices are model 0; their stored configuration must
    /// still be used rather than skipped in favour of name matching.
    func testStoredConfigurationForModelZeroIsUsed() throws {
        let device = try open(name: TestDevice.unknownName,
                              family: TestDevice.deepbluFamily, model: TestDevice.deepbluModel)

        XCTAssertEqual(String(cString: device.pointee.model), TestDevice.deepbluModelString,
                       "The stored descriptor should be the one used")
        DeviceConfiguration.closeDevice(device)
    }

    /// The stored attempt connects and fails; the name fallback reuses the same
    /// device record and succeeds. The first connection must be closed.
    func testFailedStoredAttemptFallsBackToName() throws {
        let device = try open(name: TestDevice.deepbluName,
                              family: TestDevice.maresFamily, model: TestDevice.maresModel)

        XCTAssertEqual(String(cString: device.pointee.model), TestDevice.deepbluModelString)
        XCTAssertEqual(manager.closeCount, 1, "The failed stored attempt's connection must be closed")
        DeviceConfiguration.closeDevice(device)
        XCTAssertEqual(manager.closeCount, 2)
    }

    /// A stored model Diver saved earlier may no longer exist; the name
    /// fallback must still open the device.
    func testStoredModelThatNoLongerExistsFallsBackToName() throws {
        let device = try open(name: TestDevice.deepbluName,
                              family: TestDevice.deepbluFamily, model: TestDevice.missingModel)

        XCTAssertEqual(String(cString: device.pointee.model), TestDevice.deepbluModelString)
        DeviceConfiguration.closeDevice(device)
    }

    /// When both attempts run and fail, the fallback's failure is reported:
    /// it is the attempt that got furthest.
    func testWhenBothAttemptsFailTheFallbackErrorIsReported() {
        assertThrows(.io) {
            try open(name: TestDevice.maresName,
                     family: TestDevice.deepbluFamily, model: TestDevice.missingModel)
        }
    }

    func testUnrecognisedNameWithoutStoredConfigurationThrowsUnsupported() {
        assertThrows(.unsupported) { try open(name: TestDevice.unknownName) }
    }

    func testRefusedConnectionThrowsIO() {
        manager.connectResult = false

        assertThrows(.io) { try open(name: TestDevice.deepbluName) }
    }

    /// The stored attempt fails on the connection; the name fallback cannot
    /// start. The connection failure is the cause the user needs to see.
    func testRefusedConnectionIsNotReportedAsUnsupportedWhenNameIsUnknown() {
        manager.connectResult = false

        assertThrows(.io) {
            try open(name: TestDevice.unknownName,
                     family: TestDevice.shearwaterFamily, model: TestDevice.shearwaterModel)
        }
    }

    func testOpeningWithoutBLEManagerThrowsInvalidArguments() {
        setBLEManager(nil)

        assertThrows(.invalidArguments) { try open(name: TestDevice.deepbluName) }
    }

    /// The name is unrecognised so that only the stored attempt runs; a
    /// recognised name would make a second attempt and a second connection.
    func testOpenFailingAfterConnectingClosesTheConnection() {
        assertThrows(.io) {
            try open(name: TestDevice.unknownName, family: TestDevice.maresFamily, model: TestDevice.maresModel)
        }

        XCTAssertEqual(manager.closeCount, 1, "The BLE connection opened for the failed attempt must be closed")
    }

    /// The Swift wrapper never passes NULL, so the C entry point's own guards
    /// are checked directly. A failed open must never hand back a pointer.
    func testIdentificationOpenRejectsNullArgumentsAndClearsOutput() {
        var out: UnsafeMutablePointer<device_data_t>?

        XCTAssertEqual(open_ble_device_with_identification(nil, TestDevice.deepbluName, TestDevice.address,
                                                           DC_FAMILY_NULL, 0, nil, nil), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(open_ble_device_with_identification(&out, nil, TestDevice.address,
                                                           DC_FAMILY_NULL, 0, nil, nil), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(open_ble_device_with_identification(&out, TestDevice.deepbluName, nil,
                                                           DC_FAMILY_NULL, 0, nil, nil), DC_STATUS_INVALIDARGS)

        // A non-nil placeholder that is never dereferenced.
        out = UnsafeMutablePointer(bitPattern: 0x1)
        let status = open_ble_device_with_identification(&out, TestDevice.unknownName, TestDevice.address,
                                                         DC_FAMILY_NULL, 0, nil, nil)
        XCTAssertEqual(status, DC_STATUS_UNSUPPORTED)
        XCTAssertNil(out, "A failed open must leave the output nil")
    }

    func testBLEManagerIsSetReflectsInjection() {
        XCTAssertTrue(ble_manager_is_set())

        setBLEManager(nil)

        XCTAssertFalse(ble_manager_is_set())
    }
}

// MARK: - Device Close Tests

/// Intent: Closing a device releases the BLE stream, the driver state and the
/// libdivecomputer context. Without it every download leaks all of them, and
/// the BLE connection is never shut down through the library. Some
/// drivers send a shutdown command on close; if that fails — the device has
/// gone out of range — the close must still release everything and still
/// reach the BLE layer, while reporting why the shutdown failed.

final class DeviceCloseTests: XCTestCase {

    private var manager: MockBLEManager!

    override func setUp() {
        super.setUp()
        manager = MockBLEManager()
        setBLEManager(manager)
    }

    override func tearDown() {
        setBLEManager(nil)
        manager = nil
        super.tearDown()
    }

    func testClosingDeviceWithoutShutdownCommandSucceedsAndClosesConnection() throws {
        let device = try DeviceConfiguration.openDevice(name: TestDevice.deepbluName,
                                                        deviceAddress: TestDevice.address,
                                                        family: DC_FAMILY_NULL, model: 0)
        XCTAssertEqual(manager.closeCount, 0)

        let error = DeviceConfiguration.closeDevice(device)

        XCTAssertNil(error)
        XCTAssertEqual(manager.closeCount, 1)
    }

    func testFailedShutdownReportsIOAndStillClosesConnection() throws {
        let device = try DeviceConfiguration.openDevice(name: TestDevice.shearwaterName,
                                                        deviceAddress: TestDevice.address,
                                                        family: TestDevice.shearwaterFamily,
                                                        model: TestDevice.shearwaterModel)
        XCTAssertEqual(manager.closeCount, 0)
        manager.writeResult = false

        let error = DeviceConfiguration.closeDevice(device)

        XCTAssertEqual(error, .io)
        XCTAssertEqual(manager.closeCount, 1, "Resources must be released even when the shutdown fails")
    }

    /// Shearwater sends its shutdown command without waiting for a reply, so
    /// a device that never answers still closes cleanly — and the command
    /// must actually have been sent.
    func testShutdownWithoutReplySucceeds() throws {
        let device = try DeviceConfiguration.openDevice(name: TestDevice.shearwaterName,
                                                        deviceAddress: TestDevice.address,
                                                        family: TestDevice.shearwaterFamily,
                                                        model: TestDevice.shearwaterModel)

        XCTAssertTrue(manager.writtenData.isEmpty, "Opening a Shearwater should not write anything")

        XCTAssertNil(DeviceConfiguration.closeDevice(device))

        let written = manager.writtenData.flatMap { Array($0) }
        let shutdown = TestDevice.shearwaterShutdown
        let sentShutdown = written.count >= shutdown.count
            && (0...(written.count - shutdown.count)).contains { Array(written[$0..<$0 + shutdown.count]) == shutdown }
        XCTAssertTrue(sentShutdown, "Closing a Shearwater should send its shutdown command")
        XCTAssertEqual(manager.closeCount, 1)
    }

    func testClosingNullDeviceReturnsInvalidArgs() {
        XCTAssertEqual(close_ble_device(nil), DC_STATUS_INVALIDARGS)
    }
}
