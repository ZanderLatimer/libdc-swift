import Foundation
import LibDCBridge.CoreBluetoothManagerProtocol

/// A scripted `CoreBluetoothManagerProtocol` for exercising the BLE bridge
/// without hardware.
///
/// `readDataPartial(_:)` returns the next entry from `queuedPackets` (or `nil`
/// once the queue is empty) and records the size it was asked for. `write(_:)`
/// records what it was given and returns `writeResult`. Connecting returns
/// `connectResult`; every other protocol method reports success and does
/// nothing.
final class MockBLEManager: NSObject, CoreBluetoothManagerProtocol {

    /// Packets returned by successive `readDataPartial(_:)` calls, in order.
    /// A `nil` entry simulates a failed or timed-out read.
    var queuedPackets: [Data?] = []

    /// The `requested` value of every `readDataPartial(_:)` call, in order.
    private(set) var readRequests: [Int32] = []

    /// The number of times `close()` has been called.
    private(set) var closeCount = 0

    /// The value `connect(toDevice:)` returns. Set to `false` to simulate a
    /// connection that cannot be made.
    var connectResult = true

    /// The value `write(_:)` returns. Set to `false` to simulate a write the
    /// peripheral did not accept.
    var writeResult = true

    /// Every packet passed to `write(_:)`, in order, whether or not it was
    /// accepted.
    private(set) var writtenData: [Data] = []

    // MARK: - CoreBluetoothManagerProtocol

    func connect(toDevice address: String) -> Bool { connectResult }

    func getPeripheralReadyState() -> Bool { true }

    func discoverServices() -> Bool { true }

    func enableNotifications() -> Bool { true }

    func write(_ data: Data) -> Bool {
        writtenData.append(data)
        return writeResult
    }

    func readDataPartial(_ requested: Int32) -> Data? {
        readRequests.append(requested)
        return queuedPackets.isEmpty ? nil : queuedPackets.removeFirst()
    }

    func close() {
        closeCount += 1
    }
}
