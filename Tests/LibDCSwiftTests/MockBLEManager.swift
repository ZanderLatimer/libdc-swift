import Foundation
import LibDCBridge.CoreBluetoothManagerProtocol

/// A scripted `CoreBluetoothManagerProtocol` for exercising the BLE bridge
/// without hardware.
///
/// `readDataPartial(_:)` returns the next entry from `queuedPackets` (or `nil`
/// once the queue is empty) and records the size it was asked for. Every other
/// protocol method reports success and does nothing.
final class MockBLEManager: NSObject, CoreBluetoothManagerProtocol {

    /// Packets returned by successive `readDataPartial(_:)` calls, in order.
    /// A `nil` entry simulates a failed or timed-out read.
    var queuedPackets: [Data?] = []

    /// The `requested` value of every `readDataPartial(_:)` call, in order.
    private(set) var readRequests: [Int32] = []

    /// The number of times `close()` has been called.
    private(set) var closeCount = 0

    // MARK: - CoreBluetoothManagerProtocol

    func connect(toDevice address: String) -> Bool { true }

    func getPeripheralReadyState() -> Bool { true }

    func discoverServices() -> Bool { true }

    func enableNotifications() -> Bool { true }

    func write(_ data: Data) -> Bool { true }

    func readDataPartial(_ requested: Int32) -> Data? {
        readRequests.append(requested)
        return queuedPackets.isEmpty ? nil : queuedPackets.removeFirst()
    }

    func close() {
        closeCount += 1
    }
}
