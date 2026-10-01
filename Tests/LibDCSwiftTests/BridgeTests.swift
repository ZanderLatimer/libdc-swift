import XCTest
import Foundation
import Clibdivecomputer
import LibDCBridge
import LibDCBridge.CoreBluetoothManagerProtocol

@testable import LibDCSwift

// MARK: - C Bridge Descriptor Tests

/// Intent: The C descriptor functions are the foundation of device identification.
/// find_descriptor_by_model maps (family, model) → descriptor.
/// find_descriptor_by_name maps BLE advertised name → descriptor.
/// These must resolve known devices correctly, reject unknown ones gracefully,
/// and produce descriptors that can be safely freed without leaking.

class CBridgeDescriptorTests: XCTestCase {

    func testFindDescriptorByModelKnownDevice() {
        var descriptor: OpaquePointer?
        let rc = find_descriptor_by_model(
            &descriptor,
            DC_FAMILY_SHEARWATER_PETREL,
            11 // Perdix 2
        )
        XCTAssertEqual(rc, DC_STATUS_SUCCESS)
        XCTAssertNotNil(descriptor)
        dc_descriptor_free(descriptor)
    }

    func testFindDescriptorByModelUnknownReturnsUnsupported() {
        var descriptor: OpaquePointer?
        let rc = find_descriptor_by_model(&descriptor, DC_FAMILY_NULL, 9999)
        XCTAssertEqual(rc, DC_STATUS_UNSUPPORTED)
        XCTAssertNil(descriptor)
    }

    func testFindDescriptorByNameKnownDevice() {
        var descriptor: OpaquePointer?
        let rc = find_descriptor_by_name(&descriptor, "Perdix 2")
        XCTAssertEqual(rc, DC_STATUS_SUCCESS)
        XCTAssertNotNil(descriptor)

        // Verify it resolved to the right vendor
        if let desc = descriptor {
            let vendor = String(cString: dc_descriptor_get_vendor(desc))
            XCTAssertEqual(vendor, "Shearwater")
        }
        dc_descriptor_free(descriptor)
    }

    /// NOTE: find_descriptor_by_name has a permissive fallback that uses
    /// libdivecomputer's dc_descriptor_filter(). Names containing substrings
    /// of known devices (e.g. "G2", "S1", "Computer") may false-positive.
    /// Use a name with no overlap to test the rejection path.
    func testFindDescriptorByNameUnknownReturnsUnsupported() {
        var descriptor: OpaquePointer?
        let rc = find_descriptor_by_name(&descriptor, "XYZZY_9876")
        XCTAssertEqual(rc, DC_STATUS_UNSUPPORTED)
    }

    /// Intent: The name_patterns table uses prefix matching for Cressi devices
    /// (e.g. "CARESIO_" prefix → Cressi Cartesio). This tests that the matching
    /// modes work as expected for real-world BLE names.
    func testFindDescriptorByNamePrefixMatch() {
        var descriptor: OpaquePointer?
        let rc = find_descriptor_by_name(&descriptor, "CARESIO_12345")
        XCTAssertEqual(rc, DC_STATUS_SUCCESS, "Prefix match should find Cressi Cartesio")
        if let desc = descriptor {
            let vendor = String(cString: dc_descriptor_get_vendor(desc))
            XCTAssertEqual(vendor, "Cressi")
        }
        dc_descriptor_free(descriptor)
    }
}

// MARK: - BLE Bridge Null-Safety Tests

/// Intent: The BLE bridge functions are called by libdivecomputer's C iostream layer.
/// C code cannot handle Swift exceptions or nil — it only understands error codes.
/// These functions MUST return appropriate dc_status_t error codes (never crash)
/// when called with invalid state: no manager injected, null pointers, etc.

final class BLEBridgeNullSafetyTests: XCTestCase {

    // No BLE manager is injected in the test process, so all tests below
    // exercise the "no manager" defensive paths.

    func testCreateBLEObjectWithoutManagerReturnsNull() {
        let obj = createBLEObject()
        XCTAssertNil(obj, "Should return NULL when no manager is injected")
    }

    func testFreeBLEObjectNullIsNoOp() {
        // Should not crash
        freeBLEObject(nil)
    }

    func testBleReadWithoutManagerReturnsError() {
        var buffer = [UInt8](repeating: 0, count: 64)
        var actual: Int = 0
        let rc = ble_read(nil, &buffer, 64, &actual)
        XCTAssertEqual(rc, DC_STATUS_INVALIDARGS)
    }

    func testBleWriteWithoutManagerReturnsError() {
        let data: [UInt8] = [0x01, 0x02]
        var actual: Int = 0
        let rc = ble_write(nil, data, 2, &actual)
        XCTAssertEqual(rc, DC_STATUS_INVALIDARGS)
    }

    func testBleCloseWithoutManagerIsHarmless() {
        let rc = ble_close(nil)
        XCTAssertEqual(rc, DC_STATUS_SUCCESS, "Closing with no manager should succeed (no-op)")
    }
}

// MARK: - BLE Read Bounds Tests

/// Intent: `ble_read` is where bytes from the radio enter libdivecomputer. The
/// caller supplies a buffer of a fixed size, often a small stack array, and a
/// BLE notification can be larger than that buffer. Writing past its end
/// corrupts the C stack — a memory-safety bug reachable from untrusted input
/// (LDC-001). Reporting more bytes than were written is equally unsafe, because
/// callers loop over the reported count. And because stream-style drivers read
/// a few bytes at a time, the part of a notification that did not fit must be
/// returned on later reads, in order, or the download fails with a protocol
/// error. These tests pin down all three: bounded writes, an exact byte count,
/// and no lost bytes.
///
/// Every read goes into a buffer with guard bytes after the requested size;
/// the `read(_:)` helper fails the test if any guard byte changes.

final class BLEReadBoundsTests: XCTestCase {

    // MARK: - Fixtures

    /// Fills the bytes after the requested size. Packet bytes in these tests
    /// never take this value, so an overwrite is always detected.
    private static let guardByte: UInt8 = 0xAA

    /// Number of guard bytes after the requested size. Larger than any packet
    /// used below, so an overflow would land in memory the test owns.
    private static let guardCount = 64

    /// Initial value for the reported byte count, so a test can tell whether
    /// `ble_read` wrote it.
    private static let unwrittenCount = 9_999

    private var manager: MockBLEManager!
    private var bleObject: UnsafeMutablePointer<ble_object_t>!

    override func setUp() {
        super.setUp()
        manager = MockBLEManager()
        setBLEManager(manager)
        bleObject = createBLEObject()
        XCTAssertNotNil(bleObject, "createBLEObject should succeed once a manager is injected")
    }

    override func tearDown() {
        freeBLEObject(bleObject)
        bleObject = nil
        setBLEManager(nil)
        manager = nil
        super.tearDown()
    }

    /// A packet of `count` bytes counting up from `start`.
    private func packet(_ count: Int, from start: UInt8 = 1) -> Data {
        Data((0..<count).map { start &+ UInt8($0) })
    }

    private struct ReadResult {
        let status: dc_status_t
        /// The reported byte count.
        let actual: Int
        /// The first `size` bytes of the buffer, whether written or not.
        let region: [UInt8]
        /// The bytes `ble_read` reports as written, clamped to `size`.
        var bytes: [UInt8] { Array(region.prefix(max(0, min(actual, region.count)))) }
    }

    /// Calls `ble_read` for `size` bytes, asserting that nothing beyond `size`
    /// was written and that the reported count does not exceed `size`.
    private func read(_ size: Int, file: StaticString = #filePath, line: UInt = #line) -> ReadResult {
        var buffer = [UInt8](repeating: Self.guardByte, count: size + Self.guardCount)
        var actual = Self.unwrittenCount
        let status = buffer.withUnsafeMutableBytes { ble_read(bleObject, $0.baseAddress, size, &actual) }

        XCTAssertTrue(buffer[size...].allSatisfy { $0 == Self.guardByte },
                      "ble_read wrote beyond the \(size) bytes it was asked for", file: file, line: line)
        if actual != Self.unwrittenCount {
            XCTAssertLessThanOrEqual(actual, size,
                                     "ble_read reported more bytes than it was asked for", file: file, line: line)
        }
        return ReadResult(status: status, actual: actual, region: Array(buffer[..<size]))
    }

    // MARK: - Bounds

    func testPacketSmallerThanRequestIsReturnedWhole() {
        manager.queuedPackets = [packet(10)]

        let result = read(20)

        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.actual, 10)
        XCTAssertEqual(result.bytes, Array(packet(10)))
    }

    func testPacketEqualToRequestIsReturnedWhole() {
        manager.queuedPackets = [packet(20)]

        let result = read(20)

        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.actual, 20)
        XCTAssertEqual(result.bytes, Array(packet(20)))
    }

    func testPacketOneByteLargerThanRequestIsTruncatedToRequest() {
        manager.queuedPackets = [packet(21)]

        let result = read(20)

        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.actual, 20)
        XCTAssertEqual(result.bytes, Array(packet(20)))
    }

    /// The shape of the original report: a whole notification delivered into
    /// a one-byte variable.
    func testTwentyBytePacketIntoOneByteRequestWritesOneByte() {
        manager.queuedPackets = [packet(20)]

        let result = read(1)

        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.actual, 1)
        XCTAssertEqual(result.bytes, [1])
    }

    // MARK: - Kept bytes

    func testRemainderIsReturnedOnNextReadWithoutAskingManager() {
        manager.queuedPackets = [packet(20)]

        _ = read(5)
        let second = read(15)

        XCTAssertEqual(second.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(second.actual, 15)
        XCTAssertEqual(second.bytes, Array(packet(20).suffix(15)))
        XCTAssertEqual(manager.readRequests.count, 1, "The remainder should be served without a second manager read")
    }

    func testRemainderLargerThanNextRequestIsServedAcrossSeveralReads() {
        manager.queuedPackets = [packet(20)]

        _ = read(2)
        let second = read(8)
        let third = read(8)
        let fourth = read(8)

        for result in [second, third, fourth] {
            XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        }
        XCTAssertEqual(second.bytes, Array(packet(20)[2..<10]))
        XCTAssertEqual(third.bytes, Array(packet(20)[10..<18]))
        XCTAssertEqual(fourth.bytes, Array(packet(20)[18..<20]))
        XCTAssertEqual(manager.readRequests.count, 1)
    }

    func testManagerIsAskedAgainOnceRemainderIsUsedUp() {
        manager.queuedPackets = [packet(4), packet(3, from: 0x50)]

        _ = read(2)
        _ = read(2)
        let third = read(10)

        XCTAssertEqual(third.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(third.bytes, Array(packet(3, from: 0x50)))
        XCTAssertEqual(manager.readRequests.count, 2)
    }

    /// Packet-style drivers rely on one read returning at most one
    /// notification's worth, so the remainder is not topped up from the next.
    func testRemainderIsNotMergedWithNextPacket() {
        manager.queuedPackets = [packet(10), packet(10, from: 0x50)]

        _ = read(4)
        let second = read(100)

        XCTAssertEqual(second.actual, 6)
        XCTAssertEqual(second.bytes, Array(packet(10).suffix(6)))
        XCTAssertEqual(manager.readRequests.count, 1)
    }

    func testReadingOneByteAtATimeReproducesPacketExactly() {
        manager.queuedPackets = [packet(20)]

        var collected: [UInt8] = []
        for _ in 0..<20 {
            let result = read(1)
            XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
            collected += result.bytes
        }

        XCTAssertEqual(collected, Array(packet(20)))
        XCTAssertEqual(manager.readRequests.count, 1)
    }

    /// The shape of a real stream-style download: every notification is larger
    /// than each read. Held state from one notification must not leak into
    /// the next.
    func testConsecutiveOversizedPacketsAreEachHeldAndReturnedInOrder() {
        let first = packet(20)
        let second = packet(20, from: 0x50)
        manager.queuedPackets = [first, second]

        var collected: [UInt8] = []
        for _ in 0..<8 {
            let result = read(5)
            XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
            collected += result.bytes
        }

        XCTAssertEqual(collected, Array(first) + Array(second))
        XCTAssertEqual(manager.readRequests.count, 2)
    }

    // MARK: - Requests to the manager

    func testManagerReceivesRequestedSize() {
        manager.queuedPackets = [packet(4)]

        _ = read(37)

        XCTAssertEqual(manager.readRequests, [37])
    }

    /// The protocol takes an `Int32`; a larger request must not wrap negative.
    func testRequestAboveInt32MaxIsClampedForManager() {
        manager.queuedPackets = [packet(4)]

        // The packet is short, so only its four bytes can be written, well
        // inside this buffer, despite the size passed.
        var buffer = [UInt8](repeating: Self.guardByte, count: Self.guardCount)
        var actual = Self.unwrittenCount
        let status = buffer.withUnsafeMutableBytes { ble_read(bleObject, $0.baseAddress, Int.max, &actual) }

        XCTAssertEqual(status, DC_STATUS_SUCCESS)
        XCTAssertEqual(actual, 4)
        XCTAssertEqual(manager.readRequests, [Int32.max])
    }

    func testZeroByteRequestSucceedsWithoutAskingManager() {
        manager.queuedPackets = [packet(10)]

        let result = read(0)

        XCTAssertEqual(result.status, DC_STATUS_SUCCESS)
        XCTAssertEqual(result.actual, 0)
        XCTAssertTrue(manager.readRequests.isEmpty, "A zero-byte request should not consume a notification")
    }

    // MARK: - Failures

    func testNilFromManagerReturnsIOErrorAndWritesNothing() {
        manager.queuedPackets = [nil]

        let result = read(10)

        XCTAssertEqual(result.status, DC_STATUS_IO)
        XCTAssertEqual(result.actual, 0)
        XCTAssertTrue(result.region.allSatisfy { $0 == Self.guardByte })
    }

    func testEmptyDataFromManagerReturnsIOError() {
        manager.queuedPackets = [Data()]

        let result = read(10)

        XCTAssertEqual(result.status, DC_STATUS_IO)
        XCTAssertEqual(result.actual, 0)
        XCTAssertTrue(result.region.allSatisfy { $0 == Self.guardByte })
    }

    // MARK: - Invalid arguments

    /// With a manager present, the argument checks are what stop the call. A
    /// rejected call must not consume a notification the driver never sees.
    func testNullBufferReturnsInvalidArgsWithoutConsumingPacket() {
        manager.queuedPackets = [packet(10)]
        var actual = Self.unwrittenCount

        let status = ble_read(bleObject, nil, 10, &actual)

        XCTAssertEqual(status, DC_STATUS_INVALIDARGS)
        XCTAssertTrue(manager.readRequests.isEmpty)
    }

    func testNullCountReturnsInvalidArgsWithoutConsumingPacket() {
        manager.queuedPackets = [packet(10)]
        var buffer = [UInt8](repeating: Self.guardByte, count: 10)

        let status = buffer.withUnsafeMutableBytes { ble_read(bleObject, $0.baseAddress, 10, nil) }

        XCTAssertEqual(status, DC_STATUS_INVALIDARGS)
        XCTAssertTrue(manager.readRequests.isEmpty)
        XCTAssertTrue(buffer.allSatisfy { $0 == Self.guardByte })
    }

    // MARK: - Lifetime

    func testCloseDiscardsRemainder() {
        manager.queuedPackets = [packet(20), packet(5, from: 0x50)]

        _ = read(5)
        XCTAssertEqual(ble_close(bleObject), DC_STATUS_SUCCESS)
        XCTAssertEqual(manager.closeCount, 1, "Close must still reach the manager")
        let afterClose = read(20)

        XCTAssertEqual(afterClose.bytes, Array(packet(5, from: 0x50)),
                       "Bytes from a closed connection must not be returned")
        XCTAssertEqual(manager.readRequests.count, 2)
    }

    func testFreeingObjectWithRemainderDoesNotCrash() {
        manager.queuedPackets = [packet(20)]

        XCTAssertEqual(read(5).actual, 5)

        // tearDown frees the object while it still holds 15 kept bytes. XCTest
        // cannot detect a leak; run this class under `--sanitize=address` and
        // the `leaks` tool to check the free path.
    }

    // MARK: - Purge

    /// Drivers purge input before sending a command. Held bytes are stale
    /// input from an earlier exchange and must not be read as the new reply.
    func testPurgeInputDiscardsRemainder() {
        manager.queuedPackets = [packet(20), packet(5, from: 0x50)]

        _ = read(5)
        XCTAssertEqual(ble_purge(bleObject, DC_DIRECTION_INPUT), DC_STATUS_SUCCESS)
        let afterPurge = read(20)

        XCTAssertEqual(afterPurge.bytes, Array(packet(5, from: 0x50)))
        XCTAssertEqual(manager.readRequests.count, 2)
    }

    func testPurgeAllDiscardsRemainder() {
        manager.queuedPackets = [packet(20), packet(5, from: 0x50)]

        _ = read(5)
        XCTAssertEqual(ble_purge(bleObject, DC_DIRECTION_ALL), DC_STATUS_SUCCESS)
        let afterPurge = read(20)

        XCTAssertEqual(afterPurge.bytes, Array(packet(5, from: 0x50)))
        XCTAssertEqual(manager.readRequests.count, 2)
    }

    /// Purging output says nothing about received data, so held bytes stay.
    func testPurgeOutputKeepsRemainder() {
        manager.queuedPackets = [packet(20)]

        _ = read(5)
        XCTAssertEqual(ble_purge(bleObject, DC_DIRECTION_OUTPUT), DC_STATUS_SUCCESS)
        let afterPurge = read(20)

        XCTAssertEqual(afterPurge.bytes, Array(packet(20).suffix(15)))
        XCTAssertEqual(manager.readRequests.count, 1)
    }

    func testPurgeWithNothingHeldSucceedsAndReadsNormally() {
        manager.queuedPackets = [packet(5)]

        XCTAssertEqual(ble_purge(bleObject, DC_DIRECTION_ALL), DC_STATUS_SUCCESS)
        let result = read(20)

        XCTAssertEqual(result.bytes, Array(packet(5)))
    }

    func testPurgeNullObjectReturnsInvalidArgs() {
        XCTAssertEqual(ble_purge(nil, DC_DIRECTION_ALL), DC_STATUS_INVALIDARGS)
    }
}
