import Foundation
import LibDCBridge.CoreBluetoothManagerProtocol

/// A scripted `CoreBluetoothManagerProtocol` for exercising the BLE bridge
/// without hardware.
///
/// `readDataPartial(_:)` returns the next entry from `queuedPackets` (or `nil`
/// once the queue is empty) and records the size it was asked for. `write(_:)`
/// records what it was given and returns `writeResult`. Connecting returns
/// `connectResult`; every other protocol method reports success and does
/// nothing. It implements none of the optional methods, like Diver's first
/// adapter.
class MockBLEManager: NSObject, CoreBluetoothManagerProtocol {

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

    /// The value `getPeripheralReadyState()` returns. Set to `false` once open
    /// to simulate a connection that has dropped.
    var isConnected = true

    /// The values `discoverServices()` and `enableNotifications()` return.
    var discoveryResult = true
    var notificationsResult = true

    /// Called at the start of every `readDataPartial(_:)`.
    var onRead: (() -> Void)?

    /// The value `write(_:)` returns. Set to `false` to simulate a write the
    /// peripheral did not accept.
    var writeResult = true

    /// Every packet passed to `write(_:)`, in order, whether or not it was
    /// accepted.
    private(set) var writtenData: [Data] = []

    // MARK: - CoreBluetoothManagerProtocol

    func connect(toDevice address: String) -> Bool { connectResult }

    func getPeripheralReadyState() -> Bool { isConnected }

    func discoverServices() -> Bool { discoveryResult }

    func enableNotifications() -> Bool { notificationsResult }

    func write(_ data: Data) -> Bool {
        writtenData.append(data)
        return writeResult
    }

    func readDataPartial(_ requested: Int32) -> Data? {
        readRequests.append(requested)
        onRead?()
        return queuedPackets.isEmpty ? nil : queuedPackets.removeFirst()
    }

    func close() {
        closeCount += 1
    }
}

/// A `MockBLEManager` that also implements every optional protocol method.
final class FullMockBLEManager: MockBLEManager {

    /// The value of every `setReadTimeout(_:)` call, in order.
    private(set) var readTimeouts: [Int32] = []

    /// The number of times `purgeReceivedData()` has been called.
    private(set) var purgeCount = 0

    /// Values returned by `readCharacteristic(_:)`.
    var characteristics: [UUID: Data] = [:]

    /// The value `requestPINCode()` returns; `nil` simulates the user
    /// cancelling.
    var pinCode: String?

    /// The access code held for the peripheral.
    var accessCode: Data?

    func setReadTimeout(_ milliseconds: Int32) { readTimeouts.append(milliseconds) }

    func purgeReceivedData() { purgeCount += 1 }

    func readCharacteristic(_ uuid: UUID) -> Data? { characteristics[uuid] }

    func requestPINCode() -> String? { pinCode }

    func storedAccessCode() -> Data? { accessCode }

    func storeAccessCode(_ code: Data) { accessCode = code }
}
