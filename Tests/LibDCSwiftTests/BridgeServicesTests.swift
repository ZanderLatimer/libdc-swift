import XCTest
import Synchronization
import Clibdivecomputer
import LibDCBridge
import LibDCBridge.CoreBluetoothManagerProtocol

@testable import LibDCSwift

/// The requests drivers make through `ble_ioctl`. libdivecomputer defines them
/// with macros Swift cannot import: direction (1 read, 2 write) in the top two
/// bits, then the letter "b", then a number.
private enum DriverRequest {
    static let name: UInt32 = 1 << 30 | 0x62 << 8 | 0
    static let pinCode: UInt32 = 1 << 30 | 0x62 << 8 | 1
    static let accessCode: UInt32 = 1 << 30 | 0x62 << 8 | 2
    static let storeAccessCode: UInt32 = 2 << 30 | 0x62 << 8 | 2
    static let readCharacteristic: UInt32 = 1 << 30 | 0x62 << 8 | 3
    static let unknown: UInt32 = 1 << 30 | 0x62 << 8 | 99
}

// MARK: - Driver Request Tests

/// Intent: Some dive computers need more than reading and writing: Oceanic
/// wants the Bluetooth name, Cressi a direct read, and Pelagic a PIN code.
/// Without them those computers open and then fail, or never open. The
/// answers go into fixed C buffers, so none may be overrun.

final class DriverRequestTests: XCTestCase {

    private var manager: FullMockBLEManager!
    private var object: UnsafeMutablePointer<ble_object_t>!

    override func setUp() {
        super.setUp()
        manager = FullMockBLEManager()
        setBLEManager(manager)
        object = createBLEObject()
    }

    override func tearDown() {
        freeBLEObject(object)
        object = nil
        setBLEManager(nil)
        manager = nil
        super.tearDown()
    }

    /// Makes a request with a buffer followed by guard bytes, and returns the
    /// buffer.
    private func request(_ request: UInt32, _ contents: [UInt8],
                         file: StaticString = #filePath, line: UInt = #line) -> (status: dc_status_t, buffer: [UInt8]) {
        var buffer = contents + [UInt8](repeating: 0xAA, count: 16)
        let status = buffer.withUnsafeMutableBytes { ble_ioctl(object, request, $0.baseAddress, contents.count) }
        XCTAssertTrue(buffer[contents.count...].allSatisfy { $0 == 0xAA }, "Wrote past the buffer", file: file, line: line)
        return (status, Array(buffer[..<contents.count]))
    }

    private func blank(_ count: Int) -> [UInt8] { [UInt8](repeating: 0x55, count: count) }

    func testNameIsCopiedAndTerminated() {
        setBLEObjectName(object, "FQ1")
        let result = request(DriverRequest.name, blank(9))
        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.buffer, Array("FQ1".utf8) + [0, 0, 0, 0, 0, 0])
    }

    func testLongNameIsCutShortAndStillTerminated() {
        setBLEObjectName(object, "FQ001124-EXTRA")
        XCTAssertEqual(request(DriverRequest.name, blank(9)).buffer, Array("FQ001124".utf8) + [0])
    }

    func testMissingNameIsUnsupported() {
        XCTAssertEqual(request(DriverRequest.name, blank(9)).status, DC_STATUS_UNSUPPORTED)
    }

    func testPINCodeComesFromTheManager() {
        manager.pinCode = "123456"
        let result = request(DriverRequest.pinCode, blank(7))
        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.buffer, Array("123456".utf8) + [0])
    }

    func testDecliningToEnterThePINCodeCancels() {
        XCTAssertEqual(request(DriverRequest.pinCode, blank(7)).status, DC_STATUS_CANCELLED)
    }

    /// Intent: Once the PIN has been entered the computer issues an access
    /// code. Keeping it is what saves the user from the PIN every time.
    func testAccessCodeIsStoredAndReturned() {
        XCTAssertEqual(request(DriverRequest.accessCode, blank(16)).status, DC_STATUS_UNSUPPORTED, "None stored yet")

        let code = (0..<16).map { UInt8($0) }
        XCTAssertEqual(request(DriverRequest.storeAccessCode, code).status, DC_STATUS_SUCCESS)
        XCTAssertEqual(manager.accessCode, Data(code))

        let result = request(DriverRequest.accessCode, blank(16))
        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.buffer, code)
    }

    func testStoredAccessCodeOfTheWrongSizeIsNotUsed() {
        manager.accessCode = Data(count: 64)
        let result = request(DriverRequest.accessCode, blank(16))
        XCTAssertEqual(result.status, DC_STATUS_UNSUPPORTED)
        XCTAssertEqual(result.buffer, blank(16))
    }

    private let cressiCharacteristic = UUID(uuidString: "6E400003-B5A3-F393-E0A9-E50E24DC10B8")!

    private func characteristicRequest(valueSize: Int) -> [UInt8] {
        withUnsafeBytes(of: cressiCharacteristic.uuid, Array.init) + [UInt8](repeating: 0, count: valueSize)
    }

    func testCharacteristicValueFollowsItsIdentifier() {
        manager.characteristics[cressiCharacteristic] = Data([1, 2, 3, 4, 5])
        let result = request(DriverRequest.readCharacteristic, characteristicRequest(valueSize: 5))
        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.buffer.suffix(5), [1, 2, 3, 4, 5])
    }

    /// Intent: The value comes from the radio, so its length cannot be
    /// trusted.
    func testCharacteristicValueOfTheWrongSizeIsRejected() {
        for count in [0, 4, 6, 500] {
            manager.characteristics[cressiCharacteristic] = Data(count: count)
            let sent = characteristicRequest(valueSize: 5)
            let result = request(DriverRequest.readCharacteristic, sent)
            XCTAssertEqual(result.status, DC_STATUS_DATAFORMAT, "\(count) bytes")
            XCTAssertEqual(result.buffer, sent)
        }
    }

    func testFailedCharacteristicReadAndShortRequest() {
        XCTAssertEqual(request(DriverRequest.readCharacteristic, characteristicRequest(valueSize: 5)).status, DC_STATUS_TIMEOUT)
        XCTAssertEqual(request(DriverRequest.readCharacteristic, blank(15)).status, DC_STATUS_INVALIDARGS)
    }

    func testUnknownAndInvalidRequestsAreRefused() {
        XCTAssertEqual(request(DriverRequest.unknown, blank(8)).status, DC_STATUS_UNSUPPORTED)
        XCTAssertEqual(ble_ioctl(object, DriverRequest.name, nil, 8), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(ble_ioctl(nil, DriverRequest.name, nil, 8), DC_STATUS_INVALIDARGS)
    }

    /// Intent: A mistake in the app must give an error, not a crash inside C.
    func testMissingArgumentsAreRefused() {
        var count = 0
        var byte: UInt8 = 0
        XCTAssertEqual(connectToBLEDevice(nil, "address"), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(connectToBLEDevice(object, nil), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(connectToBLEDevice(object, [CChar(bitPattern: 0xFF), 0]), DC_STATUS_INVALIDARGS, "Not text")
        XCTAssertEqual(ble_set_timeout(nil, 1000), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(ble_write(nil, &byte, 1, &count), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(ble_close(nil), DC_STATUS_SUCCESS)

        var parser: OpaquePointer?
        XCTAssertEqual(create_parser_for_device(nil, nil, DC_FAMILY_DEEPBLU_COSMIQ, 0, &byte, 1), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(create_parser_for_device(&parser, nil, DC_FAMILY_DEEPBLU_COSMIQ, 0, nil, 1), DC_STATUS_INVALIDARGS)
        XCTAssertNil(parser)
    }

    /// Intent: Once the user has cancelled, nothing more may be sent or
    /// received, or the download goes on until the computer stops answering.
    func testNothingIsExchangedAfterCancelling() {
        manager.queuedPackets = [Data([1])]
        object.pointee.cancel = { _ in 1 }
        var count = 99
        var byte: UInt8 = 0
        XCTAssertEqual(ble_read(object, &byte, 1, &count), DC_STATUS_CANCELLED)
        XCTAssertEqual(count, 0)
        XCTAssertEqual(ble_write(object, &byte, 1, &count), DC_STATUS_CANCELLED)
        XCTAssertEqual(count, 0)
        XCTAssertEqual(request(DriverRequest.name, blank(8)).status, DC_STATUS_CANCELLED)
        XCTAssertTrue(manager.writtenData.isEmpty)
        XCTAssertTrue(manager.readRequests.isEmpty)
    }

    /// Intent: Diver's first adapter has none of the optional methods. It must
    /// keep working, with each missing one reported as unsupported.
    func testAdapterWithoutOptionalMethodsIsUnsupportedNotACrash() {
        setBLEManager(MockBLEManager())
        let basic = createBLEObject()
        defer { freeBLEObject(basic) }

        var buffer = characteristicRequest(valueSize: 5)
        for name in [DriverRequest.pinCode, DriverRequest.accessCode, DriverRequest.storeAccessCode, DriverRequest.readCharacteristic] {
            XCTAssertEqual(ble_ioctl(basic, name, &buffer, buffer.count), DC_STATUS_UNSUPPORTED)
        }
        XCTAssertEqual(ble_set_timeout(basic, 1000), DC_STATUS_SUCCESS)
        XCTAssertEqual(ble_purge(basic, DC_DIRECTION_ALL), DC_STATUS_SUCCESS)
    }

    /// Intent: An i770R only answers after a handshake containing the serial
    /// number from its Bluetooth name. This runs the real driver to check the
    /// name given to `openDevice` gets there.
    func testOceanicHandshakeUsesTheAdvertisedName() {
        manager.queuedPackets = versionAnswer
        _ = try? DeviceConfiguration.openDevice(name: "FQ001124", deviceAddress: TestDevice.address,
                                                family: DC_FAMILY_NULL, model: 0)
        XCTAssertTrue(sentHandshake, "Sent \(manager.writtenData.map { Array($0) })")
    }

    /// Intent: Packets get lost. The driver must ask again rather than give up
    /// on the whole download.
    func testDriverAsksAgainAfterALostPacket() {
        manager.queuedPackets = [nil] + versionAnswer
        _ = try? DeviceConfiguration.openDevice(name: "FQ001124", deviceAddress: TestDevice.address,
                                                family: DC_FAMILY_NULL, model: 0)
        let versionRequests = manager.writtenData.filter { $0 == manager.writtenData.first }
        XCTAssertEqual(versionRequests.count, 2)
        XCTAssertTrue(sentHandshake)
    }

    /// Whether the digits of the serial number in "FQ001124" were sent.
    private var sentHandshake: Bool {
        let written = manager.writtenData.flatMap { Array($0) }
        return written.indices.contains { written[$0...].starts(with: [0, 0, 1, 1, 2, 4]) }
    }

    /// An Oceanic's answer to the version request that comes before the
    /// handshake: an acknowledgement, 16 bytes and their checksum, in two
    /// packets.
    private var versionAnswer: [Data?] {
        let answer = [0x5A] + [UInt8](repeating: 0, count: 17)
        return [
            Data([0xCD, 0xE0, 0x00, 16] + answer[..<16]),
            Data([0xCD, 0xC1, 0x00, 2] + answer[16...])
        ]
    }
}

// MARK: - Timeout and Purge Tests

/// Intent: Each driver knows how long its computer takes to answer and most
/// retry after a timeout. Without that a lost packet ends the download, and a
/// computer that has gone away takes far longer than needed to notice.

final class TimeoutAndPurgeTests: XCTestCase {

    private func withObject(_ manager: MockBLEManager, _ body: (UnsafeMutablePointer<ble_object_t>) -> Void) {
        setBLEManager(manager)
        defer { setBLEManager(nil) }
        guard let object = createBLEObject() else { return XCTFail("No object") }
        body(object)
        freeBLEObject(object)
    }

    private func readStatus(_ object: UnsafeMutablePointer<ble_object_t>) -> dc_status_t {
        var buffer = [UInt8](repeating: 0, count: 8)
        var actual = 0
        return ble_read(object, &buffer, 8, &actual)
    }

    func testDriverTimeoutReachesTheManager() {
        let manager = FullMockBLEManager()
        withObject(manager) { object in
            XCTAssertEqual(ble_set_timeout(object, 3000), DC_STATUS_SUCCESS)
            XCTAssertEqual(ble_set_timeout(object, -1), DC_STATUS_SUCCESS)
        }
        XCTAssertEqual(manager.readTimeouts, [3000, -1])
    }

    func testUnansweredReadIsATimeoutWhileConnected() {
        let manager = FullMockBLEManager()
        withObject(manager) { object in
            XCTAssertEqual(readStatus(object), DC_STATUS_TIMEOUT)
            manager.isConnected = false
            XCTAssertEqual(readStatus(object), DC_STATUS_IO, "A dropped connection must not be retried")
        }
    }

    /// Intent: An adapter with its own fixed wait would be retried several
    /// times over, turning a 15 second failure into a minute or more.
    func testAdapterThatIgnoresTimeoutsReportsIO() {
        withObject(MockBLEManager()) { XCTAssertEqual(readStatus($0), DC_STATUS_IO) }
    }

    func testPurgeReachesTheManagerForInputOnly() {
        let manager = FullMockBLEManager()
        withObject(manager) { object in
            ble_purge(object, DC_DIRECTION_OUTPUT)
            XCTAssertEqual(manager.purgeCount, 0)
            ble_purge(object, DC_DIRECTION_INPUT)
            ble_purge(object, DC_DIRECTION_ALL)
            XCTAssertEqual(manager.purgeCount, 2)
        }
    }
}

// MARK: - Manager Ownership Tests

/// Intent: The manager holds a live Bluetooth connection. A device must keep
/// using its own until it is closed, whatever else is opened meanwhile, and
/// must let go of it afterwards.

final class ManagerOwnershipTests: XCTestCase {

    override func tearDown() {
        setBLEManager(nil)
        super.tearDown()
    }

    private func open(_ name: String = TestDevice.deepbluName, cancellation: DeviceCancellation? = nil) throws
        -> UnsafeMutablePointer<device_data_t> {
        try DeviceConfiguration.openDevice(name: name, deviceAddress: TestDevice.address,
                                           family: DC_FAMILY_NULL, model: 0, cancellation: cancellation)
    }

    func testTwoDevicesEachUseTheirOwnManager() throws {
        let first = MockBLEManager()
        let second = MockBLEManager()
        setBLEManager(first)
        let firstDevice = try open(TestDevice.shearwaterName)
        setBLEManager(second)
        let secondDevice = try open()

        DeviceConfiguration.closeDevice(firstDevice)
        XCTAssertFalse(first.writtenData.isEmpty, "The shutdown command goes to the device being closed")
        XCTAssertTrue(second.writtenData.isEmpty)
        XCTAssertEqual([first.closeCount, second.closeCount], [1, 0])
        XCTAssertTrue(ble_manager_is_set(), "Closing one device must not clear another's manager")

        DeviceConfiguration.closeDevice(secondDevice)
        XCTAssertEqual([first.closeCount, second.closeCount], [1, 1])
        XCTAssertFalse(ble_manager_is_set())
    }

    func testManagerIsReleasedOnceTheDeviceIsClosed() throws {
        weak var released: MockBLEManager?
        try autoreleasepool {
            let manager = MockBLEManager()
            released = manager
            setBLEManager(manager)
            DeviceConfiguration.closeDevice(try open())
        }
        XCTAssertNil(released)
    }

    func testManagerOutlivesBeingReplacedWhileOpen() throws {
        weak var held: MockBLEManager?
        var device: UnsafeMutablePointer<device_data_t>?
        try autoreleasepool {
            let manager = MockBLEManager()
            held = manager
            setBLEManager(manager)
            device = try open()
            setBLEManager(nil)
        }
        XCTAssertNotNil(held, "An open device still needs its manager")
        autoreleasepool { _ = DeviceConfiguration.closeDevice(device!) }
        XCTAssertNil(held)
    }

    /// Intent: Connecting makes Diver's adapter take over the peripheral. If
    /// the connection is refused it must be told to hand it back, or the rest
    /// of the app stops hearing from the dive computer.
    func testRefusedConnectionStillClosesTheManager() {
        let manager = MockBLEManager()
        manager.connectResult = false
        setBLEManager(manager)
        XCTAssertThrowsError(try open())
        XCTAssertEqual(manager.closeCount, 1)
    }

    /// Intent: A computer can accept the connection and then never be ready.
    /// The app must get an answer rather than wait for ever.
    func testComputerThatNeverBecomesReadyFailsAfterTenSeconds() {
        let manager = MockBLEManager()
        manager.isConnected = false
        setBLEManager(manager)
        // Does not count time the Mac spends asleep
        let start = SuspendingClock.now
        XCTAssertThrowsError(try open()) { XCTAssertEqual($0 as? DeviceConfiguration.DeviceError, .io) }
        XCTAssertLessThan(SuspendingClock.now - start, .seconds(12))
        XCTAssertEqual(manager.closeCount, 1)
    }

    /// Intent: The same holds for every later step of connecting.
    func testFailedConnectionSetupClosesTheManager() {
        for (discovery, notifications) in [(false, true), (true, false)] {
            let manager = MockBLEManager()
            manager.discoveryResult = discovery
            manager.notificationsResult = notifications
            setBLEManager(manager)
            XCTAssertThrowsError(try open()) { XCTAssertEqual($0 as? DeviceConfiguration.DeviceError, .io) }
            XCTAssertEqual(manager.closeCount, 1)
        }
    }

    func testConcurrentReplacementIsSafe() {
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            if index.isMultiple(of: 2) {
                setBLEManager(MockBLEManager())
            } else {
                freeBLEObject(createBLEObject())
            }
        }
    }
}

// MARK: - Cancellation Tests

/// Intent: Cancel has to work at any point of a download that can last
/// minutes, and must be reported as the user's choice rather than as a fault.
/// The dive computer still needs its shutdown command, or it stays in
/// download mode and drains its battery.

final class DeviceCancellationTests: XCTestCase {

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

    private func open(_ name: String, family: dc_family_t = DC_FAMILY_NULL, model: UInt32 = 0, _ cancellation: DeviceCancellation) throws
        -> UnsafeMutablePointer<device_data_t> {
        try DeviceConfiguration.openDevice(name: name, deviceAddress: TestDevice.address,
                                           family: family, model: model, cancellation: cancellation)
    }

    func testCancellingBeforeOpeningThrowsCancelled() {
        let cancellation = DeviceCancellation()
        XCTAssertFalse(cancellation.isCancelled)
        cancellation.cancel()
        XCTAssertThrowsError(try open(TestDevice.deepbluName, cancellation)) {
            XCTAssertEqual($0 as? DeviceConfiguration.DeviceError, .cancelled)
        }
        XCTAssertEqual(manager.closeCount, 1)
    }

    /// Intent: Connecting can wait ten seconds for the computer. Cancel must
    /// not.
    func testCancellingWhileWaitingForTheConnection() {
        let cancellation = DeviceCancellation()
        cancellation.cancel()
        manager.isConnected = false
        let start = Date()
        XCTAssertThrowsError(try open(TestDevice.deepbluName, cancellation)) {
            XCTAssertEqual($0 as? DeviceConfiguration.DeviceError, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(manager.closeCount, 1)
    }

    /// Intent: The stored model is tried first and then the name. Cancelling
    /// during the first must not start the second.
    func testCancellingWhileOpeningDoesNotTryAgain() {
        let cancellation = DeviceCancellation()
        manager.onRead = { cancellation.cancel() }
        XCTAssertThrowsError(try open(TestDevice.deepbluName, family: TestDevice.maresFamily,
                                      model: TestDevice.maresModel, cancellation)) {
            XCTAssertEqual($0 as? DeviceConfiguration.DeviceError, .cancelled)
        }
        XCTAssertEqual(manager.readRequests.count, 1)
        XCTAssertEqual(manager.closeCount, 1)
    }

    func testCancellingADownloadStopsItAndStillShutsTheDeviceDown() throws {
        let cancellation = DeviceCancellation()
        let device = try open(TestDevice.shearwaterName, cancellation)
        manager.onRead = { cancellation.cancel() }

        let status = dc_device_foreach(device.pointee.device, { _, _, _, _, _ in 1 }, nil)

        XCTAssertEqual(DeviceConfiguration.DeviceError(status: status), .cancelled)
        XCTAssertEqual(manager.readRequests.count, 1)

        let writesBeforeClosing = manager.writtenData.count
        XCTAssertNil(DeviceConfiguration.closeDevice(device))
        let shutdown = manager.writtenData[writesBeforeClosing...].flatMap { Array($0) }
        XCTAssertTrue(shutdown.indices.contains { shutdown[$0...].starts(with: TestDevice.shearwaterShutdown) })
    }

    func testCancellationIsReleasedAfterClosingOrFailing() throws {
        weak var released: DeviceCancellation?
        try autoreleasepool {
            let cancellation = DeviceCancellation()
            released = cancellation
            DeviceConfiguration.closeDevice(try open(TestDevice.deepbluName, cancellation))
        }
        XCTAssertNil(released)

        try autoreleasepool {
            let cancellation = DeviceCancellation()
            released = cancellation
            XCTAssertThrowsError(try open(TestDevice.unknownName, cancellation))
        }
        XCTAssertNil(released)
    }
}

// MARK: - Fingerprint Tests

/// Intent: The fingerprint of the newest dive Diver already has lets the
/// driver skip everything older. The driver asks whenever the computer
/// identifies itself, which can be more than once per connection.

final class FingerprintTests: XCTestCase {

    /// Hands the event to the device as a driver would.
    private func sendDeviceInfo(to device: UnsafeMutablePointer<device_data_t>, model: UInt32 = 3, serial: UInt32) throws {
        typealias Emit = @convention(c) (OpaquePointer?, dc_event_type_t, UnsafeRawPointer?) -> Void
        let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "device_event_emit"))
        var info = dc_event_devinfo_t(model: model, firmware: 1, serial: serial)
        unsafeBitCast(symbol, to: Emit.self)(device.pointee.device, DC_EVENT_DEVINFO, &info)
    }

    /// Intent: A wrong model gives a wrong dive, and the computer knows best
    /// what it is. But a newer revision can report a number libdivecomputer
    /// does not list, and using that would make every dive unreadable.
    func testIdentityPrefersAReportedModelThatIsKnown() throws {
        setBLEManager(MockBLEManager())
        defer { setBLEManager(nil) }
        let device = try DeviceConfiguration.openDevice(name: TestDevice.shearwaterName, deviceAddress: TestDevice.address,
                                                        family: DC_FAMILY_NULL, model: 0)
        defer { DeviceConfiguration.closeDevice(device) }

        func model() -> UInt32? { DeviceConfiguration.identity(of: device)?.model }
        XCTAssertEqual(DeviceConfiguration.identity(of: device)?.family, .shearwaterPetrel)
        XCTAssertEqual(model(), 3, "Nothing reported yet")
        try sendDeviceInfo(to: device, model: 11, serial: 1)
        XCTAssertEqual(model(), 11)
        try sendDeviceInfo(to: device, model: 0, serial: 1)
        XCTAssertEqual(model(), 3, "Not a listed model")
    }

    func testEachLookupReplacesTheFingerprint() throws {
        setBLEManager(MockBLEManager())
        defer { setBLEManager(nil) }
        let device = try DeviceConfiguration.openDevice(name: TestDevice.shearwaterName, deviceAddress: TestDevice.address,
                                                        family: DC_FAMILY_NULL, model: 0)
        defer { DeviceConfiguration.closeDevice(device) }

        // Serial 2 has no stored dive; the others get their serial as bytes
        device.pointee.lookup_fingerprint = { _, _, serial, size in
            let number = UInt32(String(cString: serial!), radix: 16)!
            guard number != 2 else { return nil }
            let bytes = malloc(4)!.assumingMemoryBound(to: UInt8.self)
            for index in 0..<4 { bytes[index] = UInt8(number) }
            size!.pointee = 4
            return bytes
        }

        func fingerprint() -> [UInt8] {
            guard let bytes = device.pointee.fingerprint else { return [] }
            return Array(UnsafeBufferPointer(start: bytes, count: Int(device.pointee.fsize)))
        }
        try sendDeviceInfo(to: device, serial: 1)
        XCTAssertEqual(fingerprint(), [1, 1, 1, 1])
        try sendDeviceInfo(to: device, serial: 2)
        XCTAssertEqual(fingerprint(), [], "Another computer's fingerprint must not stay behind")
        try sendDeviceInfo(to: device, serial: 3)
        XCTAssertEqual(fingerprint(), [3, 3, 3, 3])
        XCTAssertEqual(device.pointee.devinfo.serial, 3)
    }
}

// MARK: - Device Log Tests

/// Intent: When a download fails in the field, the driver's own messages are
/// the only explanation there is. They must reach Diver's log, and nothing
/// may be printed when it has not asked.

final class DeviceLogTests: XCTestCase {

    private final class Recorder: Sendable {
        let messages = Mutex<[(level: DeviceLog.Level, text: String)]>([])
    }

    private var recorder: Recorder!

    override func setUp() {
        super.setUp()
        recorder = Recorder()
        setBLEManager(MockBLEManager())
    }

    override func tearDown() {
        DeviceLog.setHandler(nil)
        setBLEManager(nil)
        super.tearDown()
    }

    private func record(level: DeviceLog.Level) {
        DeviceLog.setHandler(level: level) { [recorder] level, text in
            recorder!.messages.withLock { $0.append((level, text)) }
        }
    }

    private var messages: [(level: DeviceLog.Level, text: String)] { recorder.messages.withLock { $0 } }

    /// Fails inside the driver, because the computer never answers.
    private func failToOpen() {
        XCTAssertThrowsError(try DeviceConfiguration.openDevice(name: TestDevice.maresName, deviceAddress: TestDevice.address,
                                                                family: DC_FAMILY_NULL, model: 0))
    }

    func testMessagesFromTheDriverAndTheBridgeAreDelivered() {
        record(level: .error)
        failToOpen()
        XCTAssertTrue(messages.contains { $0.text.hasPrefix("Failed to open the device") }, "Bridge: \(messages)")
        XCTAssertTrue(messages.contains { !$0.text.hasPrefix("Failed to open the device") }, "Driver: \(messages)")
        XCTAssertTrue(messages.allSatisfy { $0.level == .error })
    }

    func testLevelControlsTheDetail() {
        record(level: .debug)
        failToOpen()
        XCTAssertTrue(messages.contains { $0.level > .error })
    }

    /// Intent: The bytes exchanged include the user's dives, the serial number
    /// and any PIN or access code. An app logging at `info` must not collect
    /// them by accident.
    func testExchangedBytesAreOnlyLoggedAtDebug() {
        record(level: .info)
        failToOpen()
        XCTAssertFalse(messages.contains { $0.text.contains("data=") }, "\(messages)")

        record(level: .debug)
        failToOpen()
        let dumps = messages.filter { $0.text.contains("data=") }
        XCTAssertFalse(dumps.isEmpty)
        XCTAssertTrue(dumps.allSatisfy { $0.level == .debug })
    }

    /// Intent: An app that has not implemented a method some computers need gets
    /// "unsupported", which looks like an unsupported computer. The log has to
    /// say which it was.
    func testMissingManagerMethodIsNamed() {
        record(level: .warning)
        let object = createBLEObject()
        defer { freeBLEObject(object) }
        var buffer = [UInt8](repeating: 0, count: 7)
        XCTAssertEqual(ble_ioctl(object, DriverRequest.pinCode, &buffer, 7), DC_STATUS_UNSUPPORTED)
        XCTAssertTrue(messages.contains { $0.text.contains("requestPINCode") }, "\(messages)")
    }

    func testNothingIsDeliveredOnceTheHandlerIsRemoved() {
        record(level: .debug)
        DeviceLog.setHandler(nil)
        failToOpen()
        XCTAssertTrue(messages.isEmpty)
    }
}
