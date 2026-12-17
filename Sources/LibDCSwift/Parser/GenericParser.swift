import Foundation
import Clibdivecomputer
import LibDCBridge

/// Turns the raw bytes of a downloaded dive into a `DiveData`, for any dive
/// computer libdivecomputer can parse.
public enum GenericParser {

    /// Why a dive could not be parsed.
    public enum ParserError: Error {
        /// The arguments were invalid, or the dive's date does not exist.
        case invalidParameters
        /// The parser could not be created.
        case parserCreationFailed(dc_status_t)
        /// The date and time could not be read.
        case datetimeRetrievalFailed(dc_status_t)
        /// The samples could not be read.
        case sampleProcessingFailed(dc_status_t)
    }

    /// A summary field paired with the C type libdivecomputer writes for it.
    /// Every field the parser reads is listed here, so the pairing is stated
    /// once and a call site cannot ask for the wrong type.
    private struct Field<Value> {
        let type: dc_field_type_t
        /// The value to start from before libdivecomputer fills it in. Stands
        /// for an entry of a list that cannot be read.
        let initial: Value

        static var divetime: Field<UInt32> { .init(type: DC_FIELD_DIVETIME, initial: 0) }
        static var maxDepth: Field<Double> { .init(type: DC_FIELD_MAXDEPTH, initial: 0) }
        static var avgDepth: Field<Double> { .init(type: DC_FIELD_AVGDEPTH, initial: 0) }
        static var gasMixCount: Field<UInt32> { .init(type: DC_FIELD_GASMIX_COUNT, initial: 0) }
        static var gasMix: Field<dc_gasmix_t> { .init(type: DC_FIELD_GASMIX, initial: .init()) }
        static var tankCount: Field<UInt32> { .init(type: DC_FIELD_TANK_COUNT, initial: 0) }
        static var tank: Field<dc_tank_t> { .init(type: DC_FIELD_TANK, initial: .unknown) }
        static var salinity: Field<dc_salinity_t> { .init(type: DC_FIELD_SALINITY, initial: .init()) }
        static var atmospheric: Field<Double> { .init(type: DC_FIELD_ATMOSPHERIC, initial: 0) }
        static var surfaceTemperature: Field<Double> { .init(type: DC_FIELD_TEMPERATURE_SURFACE, initial: 0) }
        static var minTemperature: Field<Double> { .init(type: DC_FIELD_TEMPERATURE_MINIMUM, initial: 0) }
        static var maxTemperature: Field<Double> { .init(type: DC_FIELD_TEMPERATURE_MAXIMUM, initial: 0) }
        static var diveMode: Field<dc_divemode_t> { .init(type: DC_FIELD_DIVEMODE, initial: DC_DIVEMODE_OC) }
        static var decoModel: Field<dc_decomodel_t> { .init(type: DC_FIELD_DECOMODEL, initial: .init()) }
        static var location: Field<dc_location_t> { .init(type: DC_FIELD_LOCATION, initial: .init()) }
    }

    /// Reads a summary field, or returns `nil` if the driver does not report
    /// it.
    /// - Parameter index: Which entry to read, for the gas mix and tank fields
    private static func read<Value>(_ field: Field<Value>, index: UInt32 = 0, from parser: OpaquePointer) -> Value? {
        var value = field.initial
        let status = withUnsafeMutableBytes(of: &value) {
            dc_parser_get_field(parser, field.type, index, $0.baseAddress)
        }
        return status == DC_STATUS_SUCCESS ? value : nil
    }

    /// Reads every entry of a field that comes with a count.
    private static func readAll<Value>(_ field: Field<Value>, count: Field<UInt32>, from parser: OpaquePointer) -> [Value] {
        entries(count: read(count, from: parser) ?? 0, placeholder: field.initial) {
            read(field, index: $0, from: parser)
        }
    }

    /// Reads `count` entries by index. One that cannot be read becomes the
    /// placeholder, because samples refer to tanks and gas mixes by position.
    static func entries<Value>(count: UInt32, placeholder: Value, read: (UInt32) -> Value?) -> [Value] {
        (0..<count).map { read($0) ?? placeholder }
    }

    /// Parses the raw data of one dive.
    /// - Parameters:
    ///   - family: The family of the dive computer
    ///   - model: The model number within the family. During a download, take
    ///     both from `DeviceConfiguration.identity(of:)`; a model guessed from
    ///     the name can be wrong, and then so is the dive.
    ///   - diveNumber: The number to give the dive
    ///   - diveData: The dive's raw data
    ///   - dataSize: The size of `diveData` in bytes
    ///   - fingerprint: The dive's fingerprint, as `dc_device_foreach` supplies
    ///     it alongside the data
    ///   - context: The libdivecomputer context to log through, normally the
    ///     open device's `context`. With `nil`, driver diagnostics are lost.
    /// - Throws: `ParserError` if the dive cannot be parsed
    public static func parseDiveData(
        family: DeviceConfiguration.DeviceFamily,
        model: UInt32,
        diveNumber: Int,
        diveData: UnsafePointer<UInt8>,
        dataSize: Int,
        fingerprint: Data?,
        context: OpaquePointer?
    ) throws -> DiveData {
        guard dataSize >= 0 else { throw ParserError.invalidParameters }

        var newParser: OpaquePointer?
        let status = create_parser_for_device(&newParser, context, family.asDCFamily, model, diveData, dataSize)
        guard status == DC_STATUS_SUCCESS, let parser = newParser else {
            throw ParserError.parserCreationFailed(status)
        }
        defer { dc_parser_destroy(parser) }

        var datetime = dc_datetime_t()
        let datetimeStatus = dc_parser_get_datetime(parser, &datetime)
        guard datetimeStatus == DC_STATUS_SUCCESS else {
            throw ParserError.datetimeRetrievalFailed(datetimeStatus)
        }
        let (date, timeZoneOffset) = try convert(datetime)

        let samples = try collectSamples(from: parser, family: family)

        // Prefer the dive computer's own figures, and fall back to the profile
        // when the driver does not report one
        return DiveData(
            number: diveNumber,
            fingerprint: fingerprint,
            datetime: date,
            timeZoneOffset: timeZoneOffset,
            maxDepth: read(.maxDepth, from: parser).flatMap { $0.isFinite ? $0 : nil } ?? samples.maxDepth,
            avgDepth: read(.avgDepth, from: parser).flatMap { $0.isFinite ? $0 : nil } ?? samples.calculateAverageDepth(),
            divetime: read(.divetime, from: parser).map { TimeInterval($0) } ?? samples.maxTime,
            profile: samples.profile,
            gasMixes: readAll(.gasMix, count: .gasMixCount, from: parser).map { GasMix($0) },
            tanks: readAll(.tank, count: .tankCount, from: parser).map { DiveData.Tank($0) },
            salinity: read(.salinity, from: parser).map { DiveData.Salinity($0) },
            atmospheric: read(.atmospheric, from: parser),
            surfaceTemperature: read(.surfaceTemperature, from: parser) ?? samples.surfaceTemperature,
            minTemperature: read(.minTemperature, from: parser) ?? samples.minTemperature,
            maxTemperature: read(.maxTemperature, from: parser) ?? samples.maxTemperature,
            diveMode: read(.diveMode, from: parser).flatMap { DiveData.DiveMode($0) },
            decoModel: read(.decoModel, from: parser).map { DiveData.DecoModel($0) },
            location: read(.location, from: parser).map { DiveData.Location($0) },
            maxCNS: samples.maxCNS
        )
    }

    /// Runs the driver over every sample of the dive.
    private static func collectSamples(from parser: OpaquePointer, family: DeviceConfiguration.DeviceFamily) throws -> SampleCollector {
        let collector = SampleCollector(family: family)
        // The callback only runs during the call, while `collector` is alive
        let status = withExtendedLifetime(collector) {
            dc_parser_samples_foreach(parser, { type, value, userdata in
                guard let userdata, let value else { return }
                Unmanaged<SampleCollector>.fromOpaque(userdata).takeUnretainedValue().handle(type, value.pointee)
            }, Unmanaged.passUnretained(collector).toOpaque())
        }
        guard status == DC_STATUS_SUCCESS else {
            throw ParserError.sampleProcessingFailed(status)
        }
        guard !collector.isOverfull else {
            throw ParserError.sampleProcessingFailed(DC_STATUS_DATAFORMAT)
        }
        collector.finish()
        return collector
    }

    /// Converts a dive computer's clock reading to a date, in the computer's
    /// time zone if it reports one and this device's otherwise.
    private static func convert(_ datetime: dc_datetime_t) throws -> (date: Date, timeZoneOffset: Int?) {
        // DC_TIMEZONE_NONE, which Swift cannot import
        let offset = datetime.timezone == Int32.min ? nil : Int(datetime.timezone)

        var calendar = Calendar(identifier: .gregorian)
        if let offset {
            guard let timeZone = TimeZone(secondsFromGMT: offset) else { throw ParserError.invalidParameters }
            calendar.timeZone = timeZone
        }

        let components = DateComponents(
            year: Int(datetime.year), month: Int(datetime.month), day: Int(datetime.day),
            hour: Int(datetime.hour), minute: Int(datetime.minute), second: Int(datetime.second)
        )
        // Calendar turns a date that does not exist into a nearby one, so check
        // first. The check uses GMT because a dive computer's clock does not
        // skip the hour that local time does when summer time starts.
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = .gmt
        guard components.isValidDate(in: gmt), let date = calendar.date(from: components) else { throw ParserError.invalidParameters }
        return (date, offset)
    }
}
