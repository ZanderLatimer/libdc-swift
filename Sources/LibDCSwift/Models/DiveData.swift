import Foundation

// MARK: - Dive Event

/// Something a dive computer recorded at a moment in the dive, such as an
/// ascent warning or a bookmark.
public struct DiveEvent: Hashable, Codable, Sendable {

    /// What happened. Which of these a computer records varies by model.
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case decoStop
        case remainingBottomTime
        case ascent
        case ceiling
        case workload
        case transmitter
        case violation
        case bookmark
        case surface
        case safetyStop
        case mandatorySafetyStop
        case gasChange
        case deepStop
        case ceilingSafetyStop
        case floor
        case diveTime
        case maxDepth
        case oxygenLimit
        case po2
        case airTime
        case rgbm
        case heading
        case tissueLevel

        public var description: String {
            switch self {
            case .decoStop: return "Deco Stop Required"
            case .remainingBottomTime: return "Remaining Bottom Time Warning"
            case .ascent: return "Ascent Rate Warning"
            case .ceiling: return "Ceiling Violation"
            case .workload: return "Workload Warning"
            case .transmitter: return "Transmitter Warning"
            case .violation: return "Violation"
            case .bookmark: return "Bookmark"
            case .surface: return "Surface"
            case .safetyStop: return "Safety Stop"
            case .mandatorySafetyStop: return "Mandatory Safety Stop"
            case .gasChange: return "Gas Mix Changed"
            case .deepStop: return "Deep Stop"
            case .ceilingSafetyStop: return "Safety Stop Ceiling Violation"
            case .floor: return "Floor Reached"
            case .diveTime: return "Dive Time Alarm"
            case .maxDepth: return "Maximum Depth Alarm"
            case .oxygenLimit: return "Oxygen Limit Warning"
            case .po2: return "PPO2 Warning"
            case .airTime: return "Air Time Warning"
            case .rgbm: return "RGBM Warning"
            case .heading: return "Heading Set"
            case .tissueLevel: return "Tissue Level Warning"
            }
        }
    }

    /// Whether the event is a single moment or one end of a span. A computer
    /// that records spans sends a `begin` and later an `end` of the same kind.
    public enum Phase: String, Codable, Sendable {
        case instant
        case begin
        case end
    }

    public let kind: Kind
    public let phase: Phase
    /// A number whose meaning depends on the kind and the computer; 0 when
    /// there is none.
    public let value: UInt32

    public init(_ kind: Kind, phase: Phase = .instant, value: UInt32 = 0) {
        self.kind = kind
        self.phase = phase
        self.value = value
    }

    public var description: String { kind.description }
}

// MARK: - Sensor Readings

/// The pressure in one tank.
public struct TankPressure: Hashable, Codable, Sendable {
    /// The tank's position in `DiveData.tanks`, or `nil` if the computer did
    /// not say which tank it read. Check it against `tanks.count` first: some
    /// computers, such as the OSTC and Oceanic ones, report pressures without
    /// describing any tanks.
    public let tank: Int?
    /// Pressure (bar)
    public let pressure: Double

    public init(tank: Int?, pressure: Double) {
        self.tank = tank
        self.pressure = pressure
    }
}

/// An oxygen partial pressure reading.
public struct PPO2Reading: Hashable, Codable, Sendable {
    /// The oxygen sensor that was read, or `nil` for the figure the computer
    /// itself worked out, for example by averaging its sensors.
    public let sensor: Int?
    /// Oxygen partial pressure (bar)
    public let value: Double

    public init(sensor: Int?, value: Double) {
        self.sensor = sensor
        self.value = value
    }
}

// MARK: - Profile Point

/// One sample of a dive profile. Many computers record some readings less often
/// than others, so a reading missing from this sample normally carries its last
/// known value, and `nil` or an empty array means it has not been reported so
/// far in the dive.
///
/// Shearwater computers are the exception. They send tank pressures, PPO2,
/// setpoint and remaining bottom time with every sample they are known, so for
/// those `nil` or empty means the reading was not available at that moment, for
/// example because the transmitter was out of contact.
public struct DiveProfilePoint: Hashable, Codable, Sendable {
    /// Time since the start of the dive (seconds)
    public let time: TimeInterval
    /// Depth (metres)
    public let depth: Double
    /// Water temperature (Celsius)
    public let temperature: Double?
    /// The latest pressure of each tank, ordered by tank
    public let tankPressures: [TankPressure]
    /// The latest reading of each oxygen sensor, the computer's own figure
    /// first
    public let ppo2Readings: [PPO2Reading]
    /// Events recorded during this sample, in order
    public let events: [DiveEvent]

    /// No-decompression limit (seconds)
    public let ndl: UInt32?
    /// Depth of the required decompression stop (metres)
    public let decoStop: Double?
    /// Duration of the required decompression stop (seconds)
    public let decoTime: UInt32?
    /// Time to surface (seconds)
    public let tts: UInt32?

    /// The position in `DiveData.gasMixes` of the gas being breathed. Check it
    /// against `gasMixes.count` first, as it comes from the computer.
    public let currentGas: Int?
    /// CNS oxygen toxicity (percentage)
    public let cns: Double?

    /// Remaining bottom time (minutes)
    public let rbt: UInt32?
    /// Heart rate (beats per minute)
    public let heartbeat: UInt32?
    /// Compass heading (degrees), only where the computer recorded one
    public let bearing: UInt32?
    /// Rebreather oxygen setpoint (bar)
    public let setpoint: Double?

    /// The oxygen partial pressure to show as a single figure (bar): the
    /// computer's own, or the only sensor's. `nil` when several sensors
    /// report and the computer gave no figure of its own, because choosing
    /// between sensors is a safety decision.
    public var po2: Double? {
        if let own = ppo2Readings.first(where: { $0.sensor == nil }) { return own.value }
        return ppo2Readings.count == 1 ? ppo2Readings[0].value : nil
    }

    public init(
        time: TimeInterval,
        depth: Double,
        temperature: Double? = nil,
        tankPressures: [TankPressure] = [],
        ppo2Readings: [PPO2Reading] = [],
        events: [DiveEvent] = [],
        ndl: UInt32? = nil,
        decoStop: Double? = nil,
        decoTime: UInt32? = nil,
        tts: UInt32? = nil,
        currentGas: Int? = nil,
        cns: Double? = nil,
        rbt: UInt32? = nil,
        heartbeat: UInt32? = nil,
        bearing: UInt32? = nil,
        setpoint: Double? = nil
    ) {
        self.time = time
        self.depth = depth
        self.temperature = temperature
        self.tankPressures = tankPressures
        self.ppo2Readings = ppo2Readings
        self.events = events
        self.ndl = ndl
        self.decoStop = decoStop
        self.decoTime = decoTime
        self.tts = tts
        self.currentGas = currentGas
        self.cns = cns
        self.rbt = rbt
        self.heartbeat = heartbeat
        self.bearing = bearing
        self.setpoint = setpoint
    }
}

// MARK: - Gas

/// What a gas mix or a tank was used for.
public enum GasUsage: String, Codable, Sendable {
    case none
    case oxygen
    case diluent
    case sidemount
}

/// A breathing gas, as fractions between 0 and 1.
public struct GasMix: Hashable, Codable, Sendable {
    public let helium: Double
    public let oxygen: Double
    public let nitrogen: Double
    public let usage: GasUsage

    public init(helium: Double, oxygen: Double, nitrogen: Double, usage: GasUsage) {
        self.helium = helium
        self.oxygen = oxygen
        self.nitrogen = nitrogen
        self.usage = usage
    }
}

// MARK: - Dive

/// A dive downloaded from a dive computer. An optional is `nil` when the
/// computer did not report that value.
public struct DiveData: Hashable, Codable, Sendable {
    /// The dive's number in the download it came from
    public let number: Int
    /// The bytes the dive computer itself uses to identify this dive. The same
    /// dive has the same fingerprint every time it is downloaded, so together
    /// with the computer's serial number it identifies a dive across imports.
    public let fingerprint: Data?
    /// When the dive started. Unless `timeZoneOffset` is set, the computer's
    /// clock reading was taken to be in this device's current time zone.
    public let datetime: Date
    /// The computer's own offset from GMT (seconds)
    public let timeZoneOffset: Int?

    /// Maximum depth (metres)
    public let maxDepth: Double
    /// Average depth (metres)
    public let avgDepth: Double
    /// Duration (seconds)
    public let divetime: TimeInterval

    public let profile: [DiveProfilePoint]
    public let gasMixes: [GasMix]
    public let tanks: [Tank]

    public let salinity: Salinity?
    /// Atmospheric pressure at the surface (bar)
    public let atmospheric: Double?
    /// Temperatures (Celsius)
    public let surfaceTemperature: Double?
    public let minTemperature: Double?
    public let maxTemperature: Double?

    public let diveMode: DiveMode?
    public let decoModel: DecoModel?
    public let location: Location?

    /// The highest CNS oxygen toxicity reached (percentage)
    public let maxCNS: Double?

    public struct Tank: Hashable, Codable, Sendable {
        /// Water capacity (litres)
        public let volume: Double?
        /// Rated pressure (bar)
        public let workingPressure: Double?
        /// Pressure at the start and end of the dive (bar)
        public let beginPressure: Double?
        public let endPressure: Double?
        /// Index into `DiveData.gasMixes`
        public let gasMix: Int?
        public let usage: GasUsage

        public init(volume: Double?, workingPressure: Double?, beginPressure: Double?, endPressure: Double?, gasMix: Int?, usage: GasUsage) {
            self.volume = volume
            self.workingPressure = workingPressure
            self.beginPressure = beginPressure
            self.endPressure = endPressure
            self.gasMix = gasMix
            self.usage = usage
        }
    }

    /// The water the computer was set to expect, which it uses to turn
    /// pressure into depth.
    public struct Salinity: Hashable, Codable, Sendable {
        public enum Water: String, Codable, Sendable {
            case fresh
            case salt
        }

        public let water: Water
        /// Density (kilograms per cubic metre)
        public let density: Double?

        public init(water: Water, density: Double?) {
            self.water = water
            self.density = density
        }
    }

    public struct Location: Hashable, Codable, Sendable {
        public let latitude: Double
        public let longitude: Double
        /// Altitude (metres)
        public let altitude: Double?

        public init(latitude: Double, longitude: Double, altitude: Double? = nil) {
            self.latitude = latitude
            self.longitude = longitude
            self.altitude = altitude
        }
    }

    public enum DiveMode: String, Codable, Sendable {
        case freedive
        case gauge
        case openCircuit
        case closedCircuit
        case semiClosedCircuit

        public var description: String {
            switch self {
            case .freedive: return "Freedive"
            case .gauge: return "Gauge"
            case .openCircuit: return "Open Circuit"
            case .closedCircuit: return "Closed Circuit"
            case .semiClosedCircuit: return "Semi-Closed Circuit"
            }
        }
    }

    public struct DecoModel: Hashable, Codable, Sendable {
        public let type: DecoType
        /// The computer's personal adjustment setting; 0 is neutral and higher
        /// is more conservative
        public let conservatism: Int
        /// Gradient factors (percentage), when the model uses them and the
        /// computer reports them
        public let gfLow: UInt32?
        public let gfHigh: UInt32?

        public enum DecoType: String, Codable, Sendable {
            case none
            case buhlmann
            case vpm
            case rgbm
            case dciem

            public var description: String {
                switch self {
                case .none: return "None"
                case .buhlmann: return "Bühlmann"
                case .vpm: return "VPM"
                case .rgbm: return "RGBM"
                case .dciem: return "DCIEM"
                }
            }
        }

        public init(type: DecoType, conservatism: Int, gfLow: UInt32? = nil, gfHigh: UInt32? = nil) {
            self.type = type
            self.conservatism = conservatism
            self.gfLow = gfLow
            self.gfHigh = gfHigh
        }

        public var description: String {
            switch type {
            case .buhlmann:
                if let low = gfLow, let high = gfHigh {
                    return "Bühlmann GF \(low)/\(high)"
                }
                return "Bühlmann"
            case .none:
                return "None"
            default:
                if conservatism != 0 {
                    return "\(type.description) (\(conservatism))"
                } else {
                    return type.description
                }
            }
        }
    }

    public init(
        number: Int,
        fingerprint: Data? = nil,
        datetime: Date,
        timeZoneOffset: Int? = nil,
        maxDepth: Double,
        avgDepth: Double,
        divetime: TimeInterval,
        profile: [DiveProfilePoint] = [],
        gasMixes: [GasMix] = [],
        tanks: [Tank] = [],
        salinity: Salinity? = nil,
        atmospheric: Double? = nil,
        surfaceTemperature: Double? = nil,
        minTemperature: Double? = nil,
        maxTemperature: Double? = nil,
        diveMode: DiveMode? = nil,
        decoModel: DecoModel? = nil,
        location: Location? = nil,
        maxCNS: Double? = nil
    ) {
        self.number = number
        self.fingerprint = fingerprint
        self.datetime = datetime
        self.timeZoneOffset = timeZoneOffset
        self.maxDepth = maxDepth
        self.avgDepth = avgDepth
        self.divetime = divetime
        self.profile = profile
        self.gasMixes = gasMixes
        self.tanks = tanks
        self.salinity = salinity
        self.atmospheric = atmospheric
        self.surfaceTemperature = surfaceTemperature
        self.minTemperature = minTemperature
        self.maxTemperature = maxTemperature
        self.diveMode = diveMode
        self.decoModel = decoModel
        self.location = location
        self.maxCNS = maxCNS
    }
}
