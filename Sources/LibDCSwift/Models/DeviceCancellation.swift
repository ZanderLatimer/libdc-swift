import Synchronization

/// Stops work on a dive computer from another thread.
///
/// Pass one to `DeviceConfiguration.openDevice` and call `cancel()` from
/// anywhere, for example a Cancel button. The open or download in progress
/// then ends with `DeviceError.cancelled` at its next read or write. A read
/// already waiting for the device finishes waiting first. Close the device
/// afterwards as usual.
public final class DeviceCancellation: Sendable {
    private let cancelled = Atomic(false)

    public init() {}

    public var isCancelled: Bool { cancelled.load(ordering: .acquiring) }

    /// Asks for the work to stop. This cannot be undone; use a new instance
    /// for the next device.
    public func cancel() {
        cancelled.store(true, ordering: .releasing)
    }
}
