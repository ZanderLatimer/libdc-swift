import Foundation
import LibDCBridge.CoreBluetoothManagerProtocol

/// Answers like a Shearwater Perdix 2 holding the given dives, newest first.
///
/// The replies follow what `shearwater_common.c` and `shearwater_petrel.c`
/// expect, so they prove the path from connection to parsed dive and the
/// driver's own bookkeeping, not its understanding of a real computer.
final class SimulatedShearwater: MockBLEManager {

    /// One entry of the computer's list of dives.
    struct Entry {
        var dive: SyntheticShearwaterDive
        /// Deleted on the computer, which keeps the entry but marks it
        var isDeleted = false
    }

    /// The size of a page of the list, and of each entry in it (bytes)
    private static let pageSize = 0x600
    static let entriesPerPage = pageSize / 32

    private static let listAddress: UInt32 = 0xE000_0000
    private static let diveAddress: UInt32 = 0x8000_0000
    private static let end: UInt8 = 0xC0
    private static let escape: UInt8 = 0xDB

    private let entries: [Entry]

    /// The size of each notification, including its 2-byte header
    private let notificationSize: Int

    /// The dive whose data stops part way, as if the connection dropped.
    var dropsAtDive: Int?

    /// The dive whose second block has the wrong number.
    var misnumbersDive: Int?

    /// How many dives have been asked for.
    private(set) var divesRequested = 0

    private var nextPage = 0
    private var received: [UInt8] = []
    private var transfer: [UInt8] = []
    private var transferIndex: Int?
    private var blockSize = 0

    init(_ entries: [Entry], notificationSize: Int = 20) {
        self.entries = entries
        self.notificationSize = notificationSize
    }

    convenience init(dives: [SyntheticShearwaterDive], notificationSize: Int = 20) {
        self.init(dives.map { Entry(dive: $0) }, notificationSize: notificationSize)
    }

    // MARK: - Framing

    override func write(_ data: Data) -> Bool {
        for byte in data.dropFirst(2) {
            received.append(byte)
            if byte == Self.end {
                // FF 01, the length plus one, 00, then the request
                handle(Array(unescaped(received.dropLast()).dropFirst(4)))
                received = []
            }
        }
        return super.write(data)
    }

    private func unescaped(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var result: [UInt8] = []
        var isEscaped = false
        for byte in bytes {
            if byte == Self.escape {
                isEscaped = true
            } else {
                result.append(isEscaped ? (byte == 0xDC ? Self.end : Self.escape) : byte)
                isEscaped = false
            }
        }
        return result
    }

    private func reply(_ payload: [UInt8]) {
        var frame: [UInt8] = []
        for byte in [0x01, 0xFF, UInt8(payload.count + 1), 0x00] + payload {
            switch byte {
            case Self.end: frame += [Self.escape, 0xDC]
            case Self.escape: frame += [Self.escape, 0xDD]
            default: frame.append(byte)
            }
        }
        frame.append(Self.end)

        let chunk = notificationSize - 2
        let count = (frame.count + chunk - 1) / chunk
        for index in 0..<count {
            let part = frame[index * chunk..<min((index + 1) * chunk, frame.count)]
            queuedPackets.append(Data([UInt8(count), UInt8(index)] + part))
        }
    }

    // MARK: - Requests

    private func handle(_ request: [UInt8]) {
        switch request[0] {
        case 0x22: reply([0x62, request[1], request[2]] + value(of: UInt16(request[1]) << 8 | UInt16(request[2])))
        case 0x35: startTransfer(request)
        case 0x36: sendBlock(request[1])
        case 0x37: reply([0x77, 0x00])
        default: break // The shutdown command has no reply
        }
    }

    private func value(of identifier: UInt16) -> [UInt8] {
        switch identifier {
        case 0x8010: return Array("12345678".utf8) // Serial number
        case 0x8011: return Array("V84".utf8) // Firmware
        case 0x8050: return [0xC4, 0x07] // Perdix 2 hardware
        case 0x8021: return [0x01] + bigEndian(Self.diveAddress) + [0, 0, 0, 0] // Dive format
        default: return []
        }
    }

    private func startTransfer(_ request: [UInt8]) {
        let address = request[3..<7].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        if address == Self.listAddress {
            transfer = page(nextPage)
            nextPage += 1
            transferIndex = nil
            blockSize = 128
        } else {
            let index = Int((address - Self.diveAddress) / 0x1000)
            transfer = Self.compressed(entries[index].dive.bytes)
            transferIndex = index
            divesRequested += 1
            blockSize = 144 // A whole number of 9-bit values
        }
        reply([0x75, 0x10, 0x92])
    }

    private func sendBlock(_ number: UInt8) {
        if let transferIndex, transferIndex == dropsAtDive, number == 2 {
            isConnected = false
            return
        }
        let isMisnumbered = transferIndex != nil && transferIndex == misnumbersDive && number == 2
        reply([0x76, isMisnumbered ? number + 1 : number] + transfer.prefix(blockSize))
        transfer.removeFirst(min(blockSize, transfer.count))
    }

    /// A page of the list, padded with empty entries.
    private func page(_ number: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        for index in entries.indices.dropFirst(number * Self.entriesPerPage).prefix(Self.entriesPerPage) {
            var entry = [UInt8](repeating: 0, count: 32)
            entry.replaceSubrange(0..<2, with: entries[index].isDeleted ? [0x5A, 0x23] : [0xA5, 0xC4])
            entry.replaceSubrange(4..<8, with: entries[index].dive.fingerprint)
            entry.replaceSubrange(20..<24, with: bigEndian(UInt32(index) * 0x1000))
            bytes += entry
        }
        return bytes + [UInt8](repeating: 0, count: Self.pageSize - bytes.count)
    }

    private func bigEndian(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian, Array.init)
    }

    // MARK: - Compression

    /// Compresses a dive as the computer does. Each 32-byte record is combined
    /// with the one before, so that what did not change becomes zero. Then each
    /// byte is written as 9 bits: a set bit and the byte, or a clear bit and a
    /// count of zeros. A count of 0 ends the data.
    static func compressed(_ bytes: [UInt8]) -> [UInt8] {
        let differences = bytes.indices.map { $0 < 32 ? bytes[$0] : bytes[$0] ^ bytes[$0 - 32] }

        var values: [UInt16] = []
        var zeros: UInt16 = 0
        for byte in differences {
            if byte == 0 {
                zeros += 1
                if zeros < 255 { continue }
            }
            if zeros > 0 { values.append(zeros) }
            zeros = 0
            if byte != 0 { values.append(0x100 | UInt16(byte)) }
        }
        if zeros > 0 { values.append(zeros) }
        values.append(0)
        // Eight values fill nine bytes exactly
        while values.count % 8 != 0 { values.append(0) }

        var result: [UInt8] = []
        var pending: UInt32 = 0
        var pendingBits = 0
        for value in values {
            pending = pending << 9 | UInt32(value)
            pendingBits += 9
            while pendingBits >= 8 {
                pendingBits -= 8
                result.append(UInt8(truncatingIfNeeded: pending >> UInt32(pendingBits)))
            }
        }
        return result
    }
}
