import Foundation

/// Builds a dive in Shearwater's Petrel Native Format, the format a Perdix 2
/// sends, so the whole parsing path can run without hardware.
///
/// The layout follows what `shearwater_predator_parser.c` reads, so these
/// bytes prove the parsing path works, not that the driver's reading of a
/// real device is right. A capture from a real computer is still needed for
/// that.
///
/// The format is a sequence of 32-byte records, each starting with its type:
/// opening records, samples, closing records and a final record.
struct SyntheticShearwaterDive {

    struct Sample {
        var depth: Double
        var temperature: Int8 = 20
        /// Tank pressures, in the device's units of 2 psi; 0xFFFF is "off"
        var tank1: UInt16 = 0xFFFF
        var tank2: UInt16 = 0xFFFF
        var oxygen: UInt8 = 32
        var helium: UInt8 = 0
        /// CNS (percentage)
        var cns: UInt8 = 0
        /// Required stop depth (metres); 0 means within the no-stop limit
        var decoStop: UInt16 = 0
        /// No-stop limit, or the duration of the stop (minutes)
        var decoMinutes: UInt8 = 0
        var timeToSurface: UInt16 = 0
        var closedCircuit = false
        /// Average PPO2, then each cell, in hundredths of a bar
        var averagePPO2: UInt8 = 0
        var cells: (UInt8, UInt8, UInt8) = (0, 0, 0)
        var setpoint: UInt8 = 0
        /// Records a bookmark during the sample
        var bookmark = false
    }

    var samples: [Sample]
    /// Seconds since 1970, in the computer's own local time
    var ticks: UInt32 = 1_700_000_000
    var gradientFactors: (low: UInt8, high: UInt8) = (30, 70)
    /// 0 is Bühlmann with gradient factors, 1 is VPM-B
    var decoModel: UInt8 = 0
    var density: UInt16 = 1020
    var atmosphericMillibar: UInt16 = 1013
    /// 0 is closed circuit, 1 is open circuit, 2 is gauge
    var diveMode: UInt8 = 1
    var logVersion: UInt8 = 14
    var model: UInt8 = 11
    var maxDepthDecimetres: UInt16 = 305
    var divetimeSeconds: UInt32 = 1234
    /// Teric and Tern only: hours ahead of GMT, written in the computer's minutes
    var utcOffsetMinutes: Int32 = 0
    var daylightSaving = false
    /// Latitude and longitude in hundred-thousandths of a degree
    var location: (latitude: Int32, longitude: Int32)?
    /// What the satellite receiver had: 1 is no position, 3 is a full one
    var locationStatus: UInt8 = 3

    /// The bytes the computer uses to identify the dive, which are its date.
    var fingerprint: Data { Data(bytes[12..<16]) }

    /// The record size, in bytes.
    static let recordSize = 32

    var bytes: [UInt8] {
        var records: [[UInt8]] = []

        var opening0 = Self.record(0x10)
        opening0[4] = gradientFactors.low
        opening0[5] = gradientFactors.high
        opening0.write(ticks, at: 12)
        opening0[20] = 32
        records.append(opening0)

        var opening1 = Self.record(0x11)
        opening1.write(atmosphericMillibar, at: 16)
        records.append(opening1)

        var opening2 = Self.record(0x12)
        opening2[18] = decoModel
        records.append(opening2)

        var opening3 = Self.record(0x13)
        opening3.write(density, at: 3)
        if diveMode == 0 {
            // Three calibrated cells, each reading hundredths of a bar
            opening3[6] = 0b111
            for cell in 0..<3 { opening3.write(UInt16(1000), at: 7 + cell * 2) }
        }
        records.append(opening3)

        var opening4 = Self.record(0x14)
        opening4[1] = diveMode
        opening4[16] = logVersion
        opening4.write(UInt16(1), at: 17)
        opening4[28] = location == nil ? 5 : 6
        records.append(opening4)

        var opening5 = Self.record(0x15)
        opening5.write(UInt16(10_000), at: 23)
        opening5.write(UInt32(bitPattern: utcOffsetMinutes), at: 26)
        opening5[30] = daylightSaving ? 1 : 0
        records.append(opening5)

        if let location {
            var opening9 = Self.record(0x19)
            opening9[16] = locationStatus
            opening9.write(UInt32(bitPattern: location.latitude), at: 21)
            opening9.write(UInt32(bitPattern: location.longitude), at: 25)
            records.append(opening9)
        }

        for sample in samples {
            records.append(Self.record(for: sample))
            if sample.bookmark {
                var event = Self.record(0x30)
                event[1] = 38
                event.write(UInt32(270), at: 8)
                records.append(event)
            }
        }

        for index in UInt8(0)...4 {
            var closing = Self.record(0x20 + index)
            if index == 0 {
                closing.write(maxDepthDecimetres, at: 4)
                // A 24-bit field, so the byte before it is overwritten below
                closing.write(divetimeSeconds, at: 5)
                closing.write(maxDepthDecimetres, at: 4)
            }
            records.append(closing)
        }

        var final = Self.record(0xFF)
        final[13] = model
        records.append(final)

        return records.flatMap { $0 }
    }

    private static func record(_ type: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: recordSize)
        bytes[0] = type
        return bytes
    }

    private static func record(for sample: Sample) -> [UInt8] {
        var bytes = record(0x01)
        bytes.write(UInt16((sample.depth * 10).rounded()), at: 1)
        bytes.write(sample.decoStop, at: 3)
        bytes.write(sample.timeToSurface, at: 5)
        bytes[7] = sample.averagePPO2
        bytes[8] = sample.oxygen
        bytes[9] = sample.helium
        bytes[10] = sample.decoMinutes
        bytes[12] = sample.closedCircuit ? 0x00 : 0x10
        bytes[13] = sample.cells.0
        bytes[14] = UInt8(bitPattern: sample.temperature)
        bytes[15] = sample.cells.1
        bytes[16] = sample.cells.2
        bytes[19] = sample.setpoint
        bytes.write(sample.tank2, at: 20)
        bytes[22] = 0xFF
        bytes[23] = sample.cns
        bytes.write(sample.tank1, at: 28)
        return bytes
    }
}

private extension Array where Element == UInt8 {
    /// Writes an integer in big-endian order, as Shearwater stores them.
    mutating func write<Value: FixedWidthInteger>(_ value: Value, at offset: Int) {
        for (index, byte) in Swift.withUnsafeBytes(of: value.bigEndian, Array.init).enumerated() {
            self[offset + index] = byte
        }
    }
}
