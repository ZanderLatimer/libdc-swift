import Clibdivecomputer
import LibDCBridge
import Synchronization

/// Diagnostics from this package and libdivecomputer's drivers.
public enum DeviceLog {

    /// How serious a message is, from most to least.
    public enum Level: UInt32, Comparable, CaseIterable, Sendable {
        case error = 1
        case warning
        case info
        /// Includes every byte exchanged with the dive computer, which covers
        /// the user's dives, the computer's serial number, and any PIN or
        /// access code. Not for release builds.
        case debug

        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private static let handler = Mutex<(@Sendable (Level, String) -> Void)?>(nil)

    /// Sets where messages go, replacing any earlier handler. Nothing is logged
    /// until this is called. Set it before opening a device, whose driver keeps
    /// the level in force at that moment.
    /// - Parameters:
    ///   - level: The least serious level wanted
    ///   - newHandler: Called with each message, on whichever thread produced
    ///     it, or `nil` to stop logging
    public static func setHandler(level: Level = .warning, _ newHandler: (@Sendable (Level, String) -> Void)?) {
        handler.withLock { $0 = newHandler }
        guard newHandler != nil else {
            set_bridge_log_handler(nil, DC_LOGLEVEL_NONE)
            return
        }
        set_bridge_log_handler({ level, message in
            guard let message, let level = Level(rawValue: level.rawValue) else { return }
            // Called outside the lock, so a handler may itself set another
            DeviceLog.handler.withLock { $0 }?(level, String(cString: message))
        }, dc_loglevel_t(rawValue: level.rawValue))
    }
}
