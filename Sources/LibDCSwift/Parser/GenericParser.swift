import Foundation
import Clibdivecomputer
import LibDCBridge

/*
 Generic Dive Computer Parser
 
 This parser collects comprehensive dive data from various dive computers:
 
 Basic Dive Info:
 - Dive Time: Total duration of the dive in seconds
 - Max Depth: Maximum depth reached during dive (meters)
 - Avg Depth: Average depth throughout dive (meters)
 - Atmospheric: Surface pressure (bar)
 
 Temperature Data:
 - Surface Temperature: Temperature at start of dive (Celsius)
 - Minimum Temperature: Lowest temperature during dive
 - Maximum Temperature: Highest temperature during dive
 
 Gas & Tank Information:
 - Gas Mixes: List of all gas mixes used
   * Oxygen percentage (O2)
   * Helium percentage (He)
   * Nitrogen percentage (N2)
   * Usage type (oxygen, diluent, sidemount)
 - Tank Data:
   * Volume (liters)
   * Working pressure (bar)
   * Start/End pressures
   * Associated gas mix
 
 Decompression Info:
 - Decompression Model (Bühlmann, VPM, RGBM, etc.)
 - Conservatism settings
 - Gradient Factors (low/high) for Bühlmann
 
 Location:
 - GPS coordinates (if supported)
 - Altitude of dive site
 
 Detailed Profile:
 Time series data including:
 - Depth readings
 - Temperature
 - Tank pressures
 - Events:
   * Gas switches
   * Deco/Safety stops
   * Ascent rate warnings
   * Violations
   * PPO2 warnings
   * User-set bookmarks
 
 Sample Events Legend:
 - DECOSTOP: Required decompression stop
 - ASCENT: Ascent rate warning
 - CEILING: Ceiling violation
 - WORKLOAD: Work load indication
 - TRANSMITTER: Transmitter status/warnings
 - VIOLATION: Generic violation
 - BOOKMARK: User-marked point
 - SURFACE: Surface event
 - SAFETYSTOP: Safety stop (voluntary/mandatory)
 - GASCHANGE: Gas mix switch
 - DEEPSTOP: Deep stop
 - CEILING_SAFETYSTOP: Ceiling during safety stop
 - FLOOR: Floor reached during dive
 - DIVETIME: Dive time notification
 - MAXDEPTH: Max depth reached
 - OLF: Oxygen limit fraction
 - PO2: PPO2 warning
 - AIRTIME: Remaining air time warning
 - RGBM: RGBM warning
 - HEADING: Compass heading
 - TISSUELEVEL: Tissue saturation
*/

/// A generic parser for dive computer data that supports multiple device families.
/// Uses libdivecomputer's parsing capabilities to extract dive information.
public class GenericParser {
    /// Error types that can occur during parsing
    public enum ParserError: Error {
        case invalidParameters /// Invalid parameters provided to the parser
        case parserCreationFailed(dc_status_t) /// Failed to create the parser
        case datetimeRetrievalFailed(dc_status_t) /// Failed to retrieve datetime information
        case fieldRetrievalFailed(dc_status_t) /// Failed to retrieve field data
        case sampleProcessingFailed(dc_status_t) /// Failed at processing dive samples
    }
    
    /// Retrieves a specific field from the dive data parser
    /// - Parameters:
    ///   - parser: The libdivecomputer parser instance
    ///   - type: Type of field to retrieve
    ///   - flags: Optional flags for field retrieval
    /// - Returns: The field value if successful, nil otherwise
    private static func getField<T>(_ parser: OpaquePointer?, type: dc_field_type_t, flags: UInt32 = 0) -> T? {
        let value = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { value.deallocate() }
        
        let status = dc_parser_get_field(parser, type, flags, value)
        guard status == DC_STATUS_SUCCESS else { return nil }
        
        return value.load(as: T.self)
    }
    
    /// Wrapper class for collecting sample data during parsing
    class SampleDataWrapper {
        /// The collected sample data
        var data = SampleData()
        
        /// Whether a time reading has opened a sample that has not yet been
        /// written out as a profile point.
        private var hasPendingSample = false

        /// Events for the sample being collected, attached to its point when
        /// it is written out. Events that arrive before the first time
        /// reading belong to the first sample.
        private var pendingEvents: [DiveEvent] = []

        /// Writes out the sample collected so far as a profile point, with
        /// its pending events
        private func addProfilePoint() {
            // Extract deco data
            let ndl = data.deco?.type == DC_DECO_NDL ? data.deco?.time : nil
            let decoStop = data.deco?.type == DC_DECO_DECOSTOP ? data.deco?.depth : nil
            let decoTime = data.deco?.type == DC_DECO_DECOSTOP ? data.deco?.time : nil
            let tts = data.deco?.tts

            let point = DiveProfilePoint(
                time: data.time,
                depth: data.depth,
                temperature: data.temperature,
                pressure: data.pressure.last?.value,
                po2: data.ppo2.last?.value,
                events: pendingEvents,
                ndl: ndl,
                decoStop: decoStop,
                decoTime: decoTime,
                tts: tts,
                currentGas: data.gasmix,
                cns: data.cns,
                rbt: data.rbt,
                heartbeat: data.heartbeat,
                bearing: data.bearing,
                setpoint: data.setpoint
            )
            data.profile.append(point)
            pendingEvents.removeAll()
            
            // Update maximum time
            data.maxTime = max(data.maxTime, data.time)
            
            // Track temperature ranges
            if let temp = data.temperature {
                data.tempMinimum = min(data.tempMinimum ?? temp, temp)
                data.tempMaximum = max(data.tempMaximum ?? temp, temp)
                data.lastTemperature = temp
                // The first reading stands in for the surface temperature
                if data.tempSurface == nil {
                    data.tempSurface = temp
                }
            }
        }
        
        /// Adds tank information to the sample data
        /// - Parameter tank: Tank information from the dive computer
        func addTank(_ tank: dc_tank_t) {
            data.tanks.append(GenericParser.convertTank(tank))
        }
        
        /// Sets the decompression model used for the dive
        /// - Parameter model: Decompression model information
        func setDecoModel(_ model: dc_decomodel_t) {
            data.decoModel = GenericParser.convertDecoModel(model)
        }

        /// Records one reading delivered by `dc_parser_samples_foreach`.
        ///
        /// libdivecomputer sends a time reading first for each sample, then
        /// that sample's other readings and events. A sample is therefore
        /// written out when the next time reading arrives, and the last one
        /// by `finish()`. Readings a sample does not repeat carry forward from
        /// the previous sample.
        /// - Parameters:
        ///   - type: The kind of reading
        ///   - value: The reading; only the member matching `type` is valid
        func handle(_ type: dc_sample_type_t, _ value: dc_sample_value_t) {
            switch type {
            case DC_SAMPLE_TIME:
                if hasPendingSample {
                    addProfilePoint()
                }
                data.time = TimeInterval(value.time) / 1000.0
                hasPendingSample = true

            case DC_SAMPLE_DEPTH:
                data.depth = value.depth
                data.maxDepth = max(data.maxDepth, value.depth)

            case DC_SAMPLE_PRESSURE:
                data.pressure.append((
                    tank: Int(value.pressure.tank),
                    value: value.pressure.value
                ))

            case DC_SAMPLE_TEMPERATURE:
                data.temperature = value.temperature

            case DC_SAMPLE_EVENT:
                if let event = GenericParser.convertEvent(value.event.type) {
                    pendingEvents.append(event)
                }

            case DC_SAMPLE_RBT:
                data.rbt = value.rbt

            case DC_SAMPLE_HEARTBEAT:
                data.heartbeat = value.heartbeat

            case DC_SAMPLE_BEARING:
                data.bearing = value.bearing

            case DC_SAMPLE_SETPOINT:
                data.setpoint = value.setpoint

            case DC_SAMPLE_PPO2:
                data.ppo2.append((
                    sensor: value.ppo2.sensor,
                    value: value.ppo2.value
                ))

            case DC_SAMPLE_CNS:
                data.cns = value.cns * 100.0  // Convert to percentage

            case DC_SAMPLE_DECO:
                data.deco = SampleData.DecoData(
                    type: dc_deco_type_t(rawValue: value.deco.type),
                    depth: value.deco.depth,
                    time: value.deco.time,
                    tts: value.deco.tts
                )

            case DC_SAMPLE_GASMIX:
                data.gasmix = Int(value.gasmix)

            default:
                break
            }
        }

        /// Writes out the sample still being collected once the last reading
        /// has been delivered. Calling it again has no effect.
        func finish() {
            guard hasPendingSample else { return }
            addProfilePoint()
            hasPendingSample = false
        }

        /// Calculates time-weighted average depth from profile data. Intervals
        /// where time does not advance are skipped, since the profile comes
        /// from untrusted bytes. If no time elapses at all, the plain mean of
        /// the depths is used.
        /// - Returns: Average depth in metres, or 0 if profile is empty
        func calculateAverageDepth() -> Double {
            guard data.profile.count >= 2 else {
                return data.profile.first?.depth ?? 0
            }

            var weightedSum: Double = 0
            var totalTime: TimeInterval = 0

            // Calculate time-weighted average using trapezoidal rule
            for i in 0..<(data.profile.count - 1) {
                let currentPoint = data.profile[i]
                let nextPoint = data.profile[i + 1]

                let timeInterval = nextPoint.time - currentPoint.time
                guard timeInterval > 0 else { continue }
                let avgDepthSegment = (currentPoint.depth + nextPoint.depth) / 2.0

                weightedSum += avgDepthSegment * timeInterval
                totalTime += timeInterval
            }

            guard totalTime > 0 else {
                return data.profile.reduce(0) { $0 + $1.depth } / Double(data.profile.count)
            }
            return weightedSum / totalTime
        }
    }
    
    /// Parses raw dive data into a structured DiveData object
    /// - Parameters:
    ///   - family: The family of the dive computer
    ///   - model: The specific model number
    ///   - diveNumber: Sequential number of the dive
    ///   - diveData: Raw data from the dive computer
    ///   - dataSize: Size of the raw data
    ///   - context: Optional parser context
    /// - Returns: A structured DiveData object
    /// - Throws: ParserError if parsing fails
    public static func parseDiveData(
        family: DeviceConfiguration.DeviceFamily,
        model: UInt32,
        diveNumber: Int,
        diveData: UnsafePointer<UInt8>,
        dataSize: Int,
        context: OpaquePointer? = nil
    ) throws -> DiveData {
        var parser: OpaquePointer?
        
        // Create parser based on device family
        let rc = create_parser_for_device(&parser, context, family.asDCFamily, model, diveData, size_t(dataSize))

        guard rc == DC_STATUS_SUCCESS, parser != nil else {
            throw ParserError.parserCreationFailed(rc)
        }
        
        defer {
            dc_parser_destroy(parser)
        }
        
        // Get dive time
        var datetime = dc_datetime_t()
        let datetimeStatus = dc_parser_get_datetime(parser, &datetime)
        
        guard datetimeStatus == DC_STATUS_SUCCESS else {
            throw ParserError.datetimeRetrievalFailed(datetimeStatus)
        }
        
        let wrapper = SampleDataWrapper()
        
        // Convert wrapper to UnsafeMutableRawPointer
        let wrapperPtr = UnsafeMutableRawPointer(Unmanaged.passRetained(wrapper).toOpaque())
        
        let sampleCallback: dc_sample_callback_t = { type, valuePtr, userData in
            guard let userData = userData,
                  let value = valuePtr?.pointee else { return }
            
            let wrapper = Unmanaged<SampleDataWrapper>.fromOpaque(userData).takeUnretainedValue()
            wrapper.handle(type, value)
        }
        
        let samplesStatus = dc_parser_samples_foreach(parser, sampleCallback, wrapperPtr)
        
        guard samplesStatus == DC_STATUS_SUCCESS else {
            Unmanaged<SampleDataWrapper>.fromOpaque(wrapperPtr).release()
            throw ParserError.sampleProcessingFailed(samplesStatus)
        }
        
        wrapper.finish()
        
        // Get gas mix information
        if let gasmixCount: UInt32 = getField(parser, type: DC_FIELD_GASMIX_COUNT) {
            for i in 0..<gasmixCount {
                if let gasmix: dc_gasmix_t = getField(parser, type: DC_FIELD_GASMIX, flags: UInt32(i)) {
                    let mix = GasMix(
                        helium: gasmix.helium,
                        oxygen: gasmix.oxygen,
                        nitrogen: gasmix.nitrogen,
                        usage: gasmix.usage
                    )
                    wrapper.data.gasMixes.append(mix)
                }
            }
        }
        
        // Get tank information
        if let tankCount: UInt32 = getField(parser, type: DC_FIELD_TANK_COUNT) {
            for i in 0..<tankCount {
                if let tank: dc_tank_t = getField(parser, type: DC_FIELD_TANK, flags: UInt32(i)) {
                    wrapper.addTank(tank)
                }
            }
        }
        
        // Get deco model
        if let decoModel: dc_decomodel_t = getField(parser, type: DC_FIELD_DECOMODEL) {
            wrapper.setDecoModel(decoModel)
        }
        
        // Get dive mode
        let diveMode: DiveData.DiveMode
        if let modeValue: UInt32 = getField(parser, type: DC_FIELD_DIVEMODE) {
            diveMode = switch modeValue {
            case DC_DIVEMODE_FREEDIVE.rawValue: .freedive
            case DC_DIVEMODE_GAUGE.rawValue: .gauge
            case DC_DIVEMODE_OC.rawValue: .openCircuit
            case DC_DIVEMODE_CCR.rawValue: .closedCircuit
            case DC_DIVEMODE_SCR.rawValue: .semiClosedCircuit
            default: .openCircuit
            }
        } else {
            diveMode = .openCircuit  // Default to OC if not specified
        }

        // Get environmental data fields
        if let salinity: dc_salinity_t = getField(parser, type: DC_FIELD_SALINITY) {
            wrapper.data.salinity = salinity.type == DC_WATER_SALT ? 1.025 : 1.000
        }

        if let atmospheric: Double = getField(parser, type: DC_FIELD_ATMOSPHERIC) {
            wrapper.data.atmospheric = atmospheric
        }

        // Get temperature fields
        if let tempMin: Double = getField(parser, type: DC_FIELD_TEMPERATURE_MINIMUM) {
            wrapper.data.tempMinimum = tempMin
        }

        if let tempMax: Double = getField(parser, type: DC_FIELD_TEMPERATURE_MAXIMUM) {
            wrapper.data.tempMaximum = tempMax
        }

        if let tempSurf: Double = getField(parser, type: DC_FIELD_TEMPERATURE_SURFACE) {
            wrapper.data.tempSurface = tempSurf
        }

        // Get location if available
        if let location: dc_location_t = getField(parser, type: DC_FIELD_LOCATION) {
            wrapper.data.location = DiveData.Location(
                latitude: location.latitude,
                longitude: location.longitude,
                altitude: location.altitude
            )
        }

        // Dive summary: prefer the dive computer's own figures, and fall back
        // to values computed from the profile when the driver does not
        // report one
        let deviceDivetime: UInt32? = getField(parser, type: DC_FIELD_DIVETIME)
        let deviceMaxDepth: Double? = getField(parser, type: DC_FIELD_MAXDEPTH)
        let deviceAvgDepth: Double? = getField(parser, type: DC_FIELD_AVGDEPTH)
        let divetime = deviceDivetime.map { TimeInterval($0) } ?? wrapper.data.maxTime
        let maxDepth = deviceMaxDepth ?? wrapper.data.maxDepth
        let avgDepth = deviceAvgDepth ?? wrapper.calculateAverageDepth()

        // Create date from components
        var dateComponents = DateComponents()
        dateComponents.year = Int(datetime.year)
        dateComponents.month = Int(datetime.month)
        dateComponents.day = Int(datetime.day)
        dateComponents.hour = Int(datetime.hour)
        dateComponents.minute = Int(datetime.minute)
        dateComponents.second = Int(datetime.second)
        
        let calendar = Calendar(identifier: .gregorian)
        
        // Release the retained wrapper now that we're done reading from it.
        // The local `wrapper` variable still keeps the object alive.
        Unmanaged<SampleDataWrapper>.fromOpaque(wrapperPtr).release()
        
        guard let date = calendar.date(from: dateComponents) else {
            throw ParserError.invalidParameters
        }
        
        return DiveData(
            number: diveNumber,
            datetime: date,
            maxDepth: maxDepth,
            avgDepth: avgDepth,
            divetime: divetime,
            profile: wrapper.data.profile,
            tankPressure: wrapper.data.pressure.map { $0.value },
            gasMix: wrapper.data.gasmix,
            gasMixCount: wrapper.data.gasMixes.count,
            gasMixes: wrapper.data.gasMixes.isEmpty ? nil : wrapper.data.gasMixes,
            salinity: wrapper.data.salinity,
            atmospheric: wrapper.data.atmospheric,
            surfaceTemperature: wrapper.data.tempSurface,
            minTemperature: wrapper.data.tempMinimum,
            maxTemperature: wrapper.data.tempMaximum,
            tankCount: wrapper.data.tanks.count,
            tanks: wrapper.data.tanks,
            diveMode: diveMode,
            decoModel: wrapper.data.decoModel,
            location: wrapper.data.location,
            rbt: wrapper.data.rbt,
            heartbeat: wrapper.data.heartbeat,
            bearing: wrapper.data.bearing,
            setpoint: wrapper.data.setpoint,
            ppo2Readings: wrapper.data.ppo2,
            cns: wrapper.data.cns,
            decoStop: wrapper.data.deco.map { deco in
                DiveData.DecoStop(
                    depth: deco.depth,
                    time: TimeInterval(deco.time),
                    type: Int(deco.type.rawValue)
                )
            }
        )
    }
    
    /// Maps a libdivecomputer `SAMPLE_EVENT_*` value to a `DiveEvent`.
    /// - Parameter type: The event's `type` field
    /// - Returns: The matching event, or nil for event types not represented
    private static func convertEvent(_ type: UInt32) -> DiveEvent? {
        switch type {
        case SAMPLE_EVENT_ASCENT.rawValue:
            return .ascent
        case SAMPLE_EVENT_VIOLATION.rawValue:
            return .violation
        case SAMPLE_EVENT_DECOSTOP.rawValue:
            return .decoStop
        case SAMPLE_EVENT_GASCHANGE.rawValue:
            return .gasChange
        case SAMPLE_EVENT_BOOKMARK.rawValue:
            return .bookmark
        case SAMPLE_EVENT_SAFETYSTOP.rawValue:
            return .safetyStop(mandatory: false)
        case SAMPLE_EVENT_SAFETYSTOP_MANDATORY.rawValue:
            return .safetyStop(mandatory: true)
        case SAMPLE_EVENT_CEILING.rawValue:
            return .ceiling
        case SAMPLE_EVENT_DEEPSTOP.rawValue:
            return .deepStop
        default:
            return nil
        }
    }

    private static func convertTank(_ tank: dc_tank_t) -> DiveData.Tank {
        return DiveData.Tank(
            volume: tank.volume,
            workingPressure: tank.workpressure,
            beginPressure: tank.beginpressure,
            endPressure: tank.endpressure,
            gasMix: Int(tank.gasmix),
            usage: convertUsage(tank.usage)
        )
    }
    
    private static func convertUsage(_ usage: dc_usage_t) -> DiveData.Tank.Usage {
        switch usage {
        case DC_USAGE_NONE:
            return .none
        case DC_USAGE_OXYGEN:
            return .oxygen
        case DC_USAGE_DILUENT:
            return .diluent
        case DC_USAGE_SIDEMOUNT:
            return .sidemount
        default:
            return .none
        }
    }
    
    private static func convertDecoModel(_ model: dc_decomodel_t) -> DiveData.DecoModel {
        let type: DiveData.DecoModel.DecoType
        
        switch model.type {
        case DC_DECOMODEL_BUHLMANN:
            type = .buhlmann
        case DC_DECOMODEL_VPM:
            type = .vpm
        case DC_DECOMODEL_RGBM:
            type = .rgbm
        case DC_DECOMODEL_DCIEM:
            type = .dciem
        default:
            type = .none
        }
        
        // Get conservatism level
        let conservatism = Int(model.conservatism)
        
        // Get gradient factors for Bühlmann
        let gfLow = type == .buhlmann ? UInt(model.params.gf.low) : 0
        let gfHigh = type == .buhlmann ? UInt(model.params.gf.high) : 0
        
        return DiveData.DecoModel(
            type: type,
            conservatism: conservatism,
            gfLow: UInt32(gfLow),
            gfHigh: UInt32(gfHigh)
        )
    }
} 
