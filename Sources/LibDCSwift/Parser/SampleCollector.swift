import Foundation
import Clibdivecomputer

/// Collects the readings of one dive as libdivecomputer delivers them, and
/// turns them into profile points and the summary figures that depend on
/// them.
final class SampleCollector {

    /// The most points a dive can have. A sample every second for ten days is
    /// fewer, so a dive with more is damaged.
    static let maximumPoints = 1_000_000

    /// Whether the driver sends every live reading with every sample, so that
    /// one it leaves out has been lost. Other drivers send some readings less
    /// often than they send samples, or only when they change.
    private let sendsCompleteSamples: Bool

    /// Whether the driver's no-stop limit is real. The Oceans S1 driver sends
    /// 0 for every sample.
    private let reportsNoStopLimit: Bool

    /// - Parameter family: The family of the dive computer, whose driver's
    ///   habits decide how missing readings are understood
    init(family: DeviceConfiguration.DeviceFamily? = nil) {
        sendsCompleteSamples = family == .shearwaterPetrel
        reportsNoStopLimit = family != .oceansS1
    }

    /// The profile points written out so far.
    private(set) var profile: [DiveProfilePoint] = []

    /// Whether the dive had more than `maximumPoints`. The rest are dropped, so
    /// the profile is not the whole dive.
    private(set) var isOverfull = false

    // Summary figures; nil until a reading supplies one
    private(set) var maxTime: TimeInterval = 0
    private(set) var maxDepth: Double = 0
    private(set) var surfaceTemperature: Double?
    private(set) var minTemperature: Double?
    private(set) var maxTemperature: Double?
    private(set) var maxCNS: Double?

    // The latest value of each reading, carried forward between samples
    private var time: TimeInterval = 0
    private var depth: Double = 0
    private var temperature: Double?
    private var tankPressures: [TankPressure] = []
    private var ppo2Readings: [PPO2Reading] = []
    private var deco: (type: dc_deco_type_t, depth: Double, time: UInt32, tts: UInt32)?
    private var gasMix: Int?
    private var cns: Double?
    private var rbt: UInt32?
    private var heartbeat: UInt32?
    private var bearing: UInt32?
    private var setpoint: Double?

    /// Whether a time reading has opened a sample that has not yet been
    /// written out as a profile point.
    private var hasPendingSample = false

    /// Events for the sample being collected, attached to its point when it is
    /// written out. Events that arrive before the first time reading belong to
    /// the first sample.
    private var pendingEvents: [DiveEvent] = []

    /// Records one reading delivered by `dc_parser_samples_foreach`.
    ///
    /// libdivecomputer sends a time reading first for each sample, then that
    /// sample's other readings and events. A sample is therefore written out
    /// when the next time reading arrives, and the last one by `finish()`.
    /// Readings a sample does not repeat carry forward from the previous
    /// sample, except headings, and live ones the driver would have sent if it
    /// had them.
    /// - Parameters:
    ///   - type: The kind of reading
    ///   - value: The reading; only the member matching `type` is valid
    func handle(_ type: dc_sample_type_t, _ value: dc_sample_value_t) {
        guard !isOverfull else { return }

        switch type {
        case DC_SAMPLE_TIME:
            if hasPendingSample {
                addProfilePoint()
            }
            guard profile.count < Self.maximumPoints else {
                isOverfull = true
                return
            }
            if sendsCompleteSamples {
                tankPressures.removeAll()
                ppo2Readings.removeAll()
                rbt = nil
                setpoint = nil
            }
            // Sent with every sample, or only where the diver marked one
            bearing = nil
            time = TimeInterval(value.time) / 1000.0
            hasPendingSample = true

        case DC_SAMPLE_DEPTH:
            // Damaged data can make a driver divide by zero
            guard value.depth.isFinite else { return }
            depth = value.depth
            maxDepth = max(maxDepth, value.depth)

        case DC_SAMPLE_PRESSURE:
            // Drivers use an all-ones index for a tank they cannot identify
            let tank = value.pressure.tank == UInt32.max ? nil : Int(value.pressure.tank)
            record(TankPressure(tank: tank, pressure: value.pressure.value))

        case DC_SAMPLE_TEMPERATURE:
            temperature = value.temperature

        case DC_SAMPLE_EVENT:
            if let event = DiveEvent(value) {
                pendingEvents.append(event)
            }

        case DC_SAMPLE_RBT:
            rbt = value.rbt

        case DC_SAMPLE_HEARTBEAT:
            heartbeat = value.heartbeat

        case DC_SAMPLE_BEARING:
            bearing = value.bearing

        case DC_SAMPLE_SETPOINT:
            setpoint = value.setpoint

        case DC_SAMPLE_PPO2:
            // DC_SENSOR_NONE marks the computer's own figure
            let sensor = value.ppo2.sensor == UInt32.max ? nil : Int(value.ppo2.sensor)
            record(PPO2Reading(sensor: sensor, value: value.ppo2.value))

        case DC_SAMPLE_CNS:
            let percentage = value.cns * 100.0
            cns = percentage
            maxCNS = max(maxCNS ?? percentage, percentage)

        case DC_SAMPLE_DECO:
            deco = (dc_deco_type_t(rawValue: value.deco.type), value.deco.depth, value.deco.time, value.deco.tts)

        case DC_SAMPLE_GASMIX:
            gasMix = value.gasmix == UInt32.max ? nil : Int(value.gasmix)

        default:
            break
        }
    }

    /// Writes out the sample still being collected once the last reading has
    /// been delivered. Calling it again has no effect.
    func finish() {
        guard hasPendingSample else { return }
        addProfilePoint()
        hasPendingSample = false
    }

    /// Replaces the latest pressure of a tank, keeping tanks in order.
    private func record(_ reading: TankPressure) {
        tankPressures.removeAll { $0.tank == reading.tank }
        tankPressures.append(reading)
        tankPressures.sort { ($0.tank ?? -1) < ($1.tank ?? -1) }
    }

    /// Replaces the latest reading of a sensor, keeping sensors in order.
    private func record(_ reading: PPO2Reading) {
        ppo2Readings.removeAll { $0.sensor == reading.sensor }
        ppo2Readings.append(reading)
        ppo2Readings.sort { ($0.sensor ?? -1) < ($1.sensor ?? -1) }
    }

    /// Writes out the sample collected so far as a profile point, with its
    /// pending events.
    private func addProfilePoint() {
        profile.append(DiveProfilePoint(
            time: time,
            depth: depth,
            temperature: temperature,
            tankPressures: tankPressures,
            ppo2Readings: ppo2Readings,
            events: pendingEvents,
            ndl: deco?.type == DC_DECO_NDL && reportsNoStopLimit ? deco?.time : nil,
            decoStop: deco?.type == DC_DECO_DECOSTOP ? deco?.depth : nil,
            // Drivers send 0 for a time the computer does not give
            decoTime: deco?.type == DC_DECO_DECOSTOP && deco?.time != 0 ? deco?.time : nil,
            tts: deco?.tts == 0 ? nil : deco?.tts,
            currentGas: gasMix,
            cns: cns,
            rbt: rbt,
            heartbeat: heartbeat,
            bearing: bearing,
            setpoint: setpoint
        ))
        pendingEvents.removeAll()

        maxTime = max(maxTime, time)

        if let temperature {
            minTemperature = min(minTemperature ?? temperature, temperature)
            maxTemperature = max(maxTemperature ?? temperature, temperature)
            // The first reading stands in for the surface temperature
            surfaceTemperature = surfaceTemperature ?? temperature
        }
    }

    /// Calculates time-weighted average depth from profile data. Intervals
    /// where time does not advance are skipped, since the profile comes from
    /// untrusted bytes. If no time elapses at all, the plain mean of the
    /// depths is used.
    /// - Returns: Average depth in metres, or 0 if the profile is empty
    func calculateAverageDepth() -> Double {
        guard profile.count >= 2 else { return profile.first?.depth ?? 0 }

        // Trapezoidal rule
        var weightedSum: Double = 0
        var totalTime: TimeInterval = 0
        for (current, next) in zip(profile, profile.dropFirst()) {
            let interval = next.time - current.time
            guard interval > 0 else { continue }
            weightedSum += (current.depth + next.depth) / 2.0 * interval
            totalTime += interval
        }

        guard totalTime > 0 else {
            return profile.reduce(0) { $0 + $1.depth } / Double(profile.count)
        }
        return weightedSum / totalTime
    }
}
