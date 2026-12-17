import XCTest
import Foundation
import Clibdivecomputer
import LibDCBridge

@testable import LibDCSwift

// MARK: - GenericParser Error Handling Tests

/// Intent: The parser is called with raw bytes from a dive computer.
/// Bad data must produce typed ParserError throws — never crashes, never
/// silently corrupt DiveData. The Diver app catches these to show the user
/// a meaningful error message.

class GenericParserErrorTests: XCTestCase {

    private func parse(_ bytes: [UInt8], model: UInt32 = 11) throws -> DiveData {
        try GenericParser.parseDiveData(
            family: .shearwaterPetrel, model: model, diveNumber: 1,
            diveData: bytes, dataSize: bytes.count, fingerprint: nil, context: nil
        )
    }

    /// Intent: Each stage fails with its own error, so a log says whether the
    /// computer was unknown, the data was not a dive, or a sample was wrong.
    func testEachStageFailsWithItsOwnError() {
        XCTAssertThrowsError(try parse([0xDE, 0xAD, 0xBE, 0xEF], model: 0xFFFF)) {
            guard case GenericParser.ParserError.parserCreationFailed(DC_STATUS_UNSUPPORTED) = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try parse([0xDE, 0xAD, 0xBE, 0xEF])) {
            guard case GenericParser.ParserError.datetimeRetrievalFailed(DC_STATUS_DATAFORMAT) = $0 else { return XCTFail("\($0)") }
        }
    }

    /// Intent: Empty data is not a valid dive — must throw, not crash.
    func testParserRejectsEmptyData() {
        let empty = Data()

        XCTAssertThrowsError(
            try GenericParser.parseDiveData(
                family: .shearwaterPetrel,
                model: 11,
                diveNumber: 1,
                diveData: [UInt8](empty),
                dataSize: 0,
                fingerprint: nil,
                context: nil
            )
        )
    }
}

// MARK: - Profile Sample Grouping Tests

/// Intent: libdivecomputer delivers a dive one reading at a time — a time
/// reading opens each sample and that sample's depth, temperature, pressure
/// and events follow it. Every profile point Diver charts must carry the
/// readings of its own sample. If points are written too early, the whole
/// depth curve shifts one sampling interval (10 s on a Shearwater) later than
/// the dive really happened, the first point reads 0 m, and the final sample
/// is lost.

final class ProfileGroupingTests: XCTestCase {

    // MARK: - Helpers

    private func time(_ seconds: Double) -> dc_sample_value_t {
        var value = dc_sample_value_t()
        value.time = UInt32(seconds * 1000)
        return value
    }

    private func depth(_ metres: Double) -> dc_sample_value_t {
        var value = dc_sample_value_t()
        value.depth = metres
        return value
    }

    private func temperature(_ celsius: Double) -> dc_sample_value_t {
        var value = dc_sample_value_t()
        value.temperature = celsius
        return value
    }

    private func pressure(_ bar: Double, tank: UInt32 = 0) -> dc_sample_value_t {
        var value = dc_sample_value_t()
        value.pressure.tank = tank
        value.pressure.value = bar
        return value
    }

    private func event(_ type: parser_sample_event_t, flags: parser_sample_flags_t = SAMPLE_FLAGS_NONE, value number: UInt32 = 0) -> dc_sample_value_t {
        var value = dc_sample_value_t()
        value.event.type = type.rawValue
        value.event.flags = flags.rawValue
        value.event.value = number
        return value
    }

    /// Feeds one sample (a time reading followed by a depth reading) to the
    /// collector.
    private func feedSample(_ collector: SampleCollector, time seconds: Double, depth metres: Double) {
        collector.handle(DC_SAMPLE_TIME, time(seconds))
        collector.handle(DC_SAMPLE_DEPTH, depth(metres))
    }

    // MARK: - Readings belong to their own sample

    /// Intent: The depth, temperature and pressure a computer recorded at 10 s
    /// must be plotted at 10 s, not at the next sample's time.
    func testReadingsAfterATimeReadingAppearOnThatTimesPoint() {
        let collector = SampleCollector()
        collector.handle(DC_SAMPLE_TIME, time(0))
        collector.handle(DC_SAMPLE_DEPTH, depth(3))
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(22))
        collector.handle(DC_SAMPLE_PRESSURE, pressure(200))
        collector.handle(DC_SAMPLE_TIME, time(10))
        collector.handle(DC_SAMPLE_DEPTH, depth(6))
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(21))
        collector.handle(DC_SAMPLE_PRESSURE, pressure(195))
        collector.finish()

        let profile = collector.profile
        XCTAssertEqual(profile.count, 2)
        guard profile.count == 2 else { return }
        XCTAssertEqual(profile[0].time, 0)
        XCTAssertEqual(profile[0].depth, 3)
        XCTAssertEqual(profile[0].temperature, 22)
        XCTAssertEqual(profile[0].tankPressures, [TankPressure(tank: 0, pressure: 200)])
        XCTAssertEqual(profile[1].time, 10)
        XCTAssertEqual(profile[1].depth, 6)
        XCTAssertEqual(profile[1].temperature, 21)
        XCTAssertEqual(profile[1].tankPressures, [TankPressure(tank: 0, pressure: 195)])
    }

    /// Intent: A dive profile that starts at 0 m when the computer recorded
    /// 1.5 m misdraws the descent.
    func testFirstPointCarriesTheFirstSamplesDepth() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 1.5)
        feedSample(collector, time: 10, depth: 4)
        collector.finish()

        XCTAssertEqual(collector.profile.first?.depth, 1.5)
    }

    /// Intent: The final sample — usually the surfacing — must not be dropped
    /// from the profile.
    func testFinishWritesOutTheLastSample() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        feedSample(collector, time: 10, depth: 5)
        feedSample(collector, time: 20, depth: 0.5)
        collector.finish()

        XCTAssertEqual(collector.profile.last?.time, 20)
        XCTAssertEqual(collector.profile.last?.depth, 0.5)
    }

    /// Intent: One recorded sample is one point on the chart — no extras and
    /// none missing.
    func testEachSampleProducesExactlyOnePoint() {
        let collector = SampleCollector()
        for index in 0..<5 {
            feedSample(collector, time: Double(index) * 10, depth: Double(index))
        }
        collector.finish()

        XCTAssertEqual(collector.profile.map(\.time), [0, 10, 20, 30, 40])
        XCTAssertEqual(collector.profile.map(\.depth), [0, 1, 2, 3, 4])
    }

    // MARK: - Events

    /// Intent: An event such as a bookmark is a marker on an existing sample.
    /// It must not add a second point with the same time, which makes a line
    /// chart double back on itself.
    func testEventAttachesToItsSampleWithoutAddingAPoint() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        collector.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_BOOKMARK))
        feedSample(collector, time: 10, depth: 4)
        collector.finish()

        let profile = collector.profile
        XCTAssertEqual(profile.count, 2)
        guard profile.count == 2 else { return }
        XCTAssertEqual(profile[0].events, [DiveEvent(.bookmark)])
        XCTAssertEqual(profile[1].events, [])
    }

    /// Intent: A computer can raise several warnings in one sample; all of
    /// them must reach Diver, in the order they were recorded.
    func testSeveralEventsInOneSampleAllAttachInOrder() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        collector.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_BOOKMARK))
        collector.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_ASCENT))
        collector.finish()

        XCTAssertEqual(collector.profile.count, 1)
        XCTAssertEqual(collector.profile.first?.events, [DiveEvent(.bookmark), DiveEvent(.ascent)])
    }

    /// Intent: A placeholder event carries no meaning, so it is ignored rather
    /// than turned into an empty, duplicate point.
    func testPlaceholderEventAddsNeitherAPointNorAnEvent() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        collector.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_NONE))
        collector.finish()

        XCTAssertEqual(collector.profile.count, 1)
        XCTAssertEqual(collector.profile.first?.events, [])
    }

    /// Intent: No driver checked sends an event before the first time
    /// reading, but if one does it belongs to the first sample — it must
    /// neither be lost nor create a stray point at 0 s.
    func testEventBeforeTheFirstTimeReadingAttachesToTheFirstPoint() {
        let collector = SampleCollector()
        collector.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_BOOKMARK))
        feedSample(collector, time: 0, depth: 2)
        feedSample(collector, time: 10, depth: 4)
        collector.finish()

        let profile = collector.profile
        XCTAssertEqual(profile.count, 2)
        XCTAssertEqual(profile.first?.events, [DiveEvent(.bookmark)])
    }

    // MARK: - Behaviour the change must keep

    /// Intent: Uwatec computers only send a temperature when it changes, so a
    /// sample without one must carry the last known value forward.
    func testReadingNotRepeatedBySampleCarriesForward() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 5)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(20))
        feedSample(collector, time: 10, depth: 6)
        feedSample(collector, time: 20, depth: 6)
        collector.finish()

        XCTAssertEqual(collector.profile.map(\.temperature), [20, 20, 20])
    }

    /// Intent: A dive with no samples yields an empty profile, not a single
    /// point at 0 s and 0 m.
    func testNoReadingsProducesAnEmptyProfile() {
        let collector = SampleCollector()
        collector.finish()

        XCTAssertTrue(collector.profile.isEmpty)
    }

    /// Intent: Finishing twice must not duplicate the final point.
    func testFinishTwiceDoesNotDuplicateTheLastPoint() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        feedSample(collector, time: 10, depth: 4)
        collector.finish()
        collector.finish()

        XCTAssertEqual(collector.profile.map(\.time), [0, 10])
    }

    /// Intent: A reading that arrives before the first time reading belongs
    /// to the first sample, the same as an event does.
    func testReadingBeforeTheFirstTimeReadingBelongsToTheFirstPoint() {
        let collector = SampleCollector()
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(23))
        feedSample(collector, time: 0, depth: 1)
        collector.finish()

        XCTAssertEqual(collector.profile.count, 1)
        XCTAssertEqual(collector.profile.first?.temperature, 23)
    }

    /// Intent: Drivers report time in milliseconds; profile times are seconds.
    /// Shearwater samples every 10 s, but other computers sample at fractions
    /// of a second.
    func testTimeIsConvertedFromMilliseconds() {
        let collector = SampleCollector()
        var value = dc_sample_value_t()
        value.time = 2500
        collector.handle(DC_SAMPLE_TIME, value)
        collector.finish()

        XCTAssertEqual(collector.profile.first?.time, 2.5)
    }

    // MARK: - Reading and event mapping

    /// Intent: Every sensor reading a computer records must reach the profile
    /// point unchanged. CNS arrives as a fraction and is shown as a
    /// percentage.
    func testSensorReadingsReachThePoint() {
        let collector = SampleCollector()
        collector.handle(DC_SAMPLE_TIME, time(0))
        var value = dc_sample_value_t()
        value.ppo2.sensor = 0
        value.ppo2.value = 1.2
        collector.handle(DC_SAMPLE_PPO2, value)
        value = dc_sample_value_t()
        value.setpoint = 1.3
        collector.handle(DC_SAMPLE_SETPOINT, value)
        value = dc_sample_value_t()
        value.cns = 0.25
        collector.handle(DC_SAMPLE_CNS, value)
        value = dc_sample_value_t()
        value.gasmix = 2
        collector.handle(DC_SAMPLE_GASMIX, value)
        value = dc_sample_value_t()
        value.rbt = 45
        collector.handle(DC_SAMPLE_RBT, value)
        value = dc_sample_value_t()
        value.heartbeat = 72
        collector.handle(DC_SAMPLE_HEARTBEAT, value)
        value = dc_sample_value_t()
        value.bearing = 270
        collector.handle(DC_SAMPLE_BEARING, value)
        collector.finish()

        guard let point = collector.profile.first else {
            return XCTFail("Expected one profile point")
        }
        XCTAssertEqual(point.po2, 1.2)
        XCTAssertEqual(point.setpoint, 1.3)
        XCTAssertEqual(point.cns, 25)
        XCTAssertEqual(point.currentGas, 2)
        XCTAssertEqual(point.rbt, 45)
        XCTAssertEqual(point.heartbeat, 72)
        XCTAssertEqual(point.bearing, 270)
    }

    /// Intent: The deco reading is either a no-decompression limit or a
    /// required stop; Diver shows one or the other, never both.
    func testDecoReadingMapsToNdlOrDecoStop() {
        let collector = SampleCollector()
        var value = dc_sample_value_t()
        collector.handle(DC_SAMPLE_TIME, time(0))
        value.deco.type = DC_DECO_NDL.rawValue
        value.deco.time = 600
        value.deco.depth = 0
        value.deco.tts = 0
        collector.handle(DC_SAMPLE_DECO, value)
        collector.handle(DC_SAMPLE_TIME, time(10))
        value.deco.type = DC_DECO_DECOSTOP.rawValue
        value.deco.time = 120
        value.deco.depth = 6
        value.deco.tts = 300
        collector.handle(DC_SAMPLE_DECO, value)
        collector.finish()

        let profile = collector.profile
        XCTAssertEqual(profile.count, 2)
        guard profile.count == 2 else { return }
        XCTAssertEqual(profile[0].ndl, 600)
        XCTAssertNil(profile[0].decoStop)
        XCTAssertNil(profile[0].decoTime)
        XCTAssertNil(profile[1].ndl)
        XCTAssertEqual(profile[1].decoStop, 6)
        XCTAssertEqual(profile[1].decoTime, 120)
        XCTAssertEqual(profile[1].tts, 300)
    }

    /// Intent: Drivers send 0 for a time the computer does not give. Shown as
    /// it is, "0 minutes to the surface" at 30 metres is nonsense.
    func testZeroDecoTimesMeanNotReported() {
        let collector = SampleCollector()
        var value = dc_sample_value_t()
        collector.handle(DC_SAMPLE_TIME, time(0))
        value.deco.type = DC_DECO_DECOSTOP.rawValue
        value.deco.depth = 6
        collector.handle(DC_SAMPLE_DECO, value)
        collector.finish()

        XCTAssertEqual(collector.profile.first?.decoStop, 6)
        XCTAssertNil(collector.profile.first?.decoTime)
        XCTAssertNil(collector.profile.first?.tts)
    }

    /// Intent: A safety stop is optional. Shown as required decompression, it
    /// would tell the diver they had broken a limit they had not.
    func testOptionalStopsAreNotRequiredStops() {
        for optional in [DC_DECO_SAFETYSTOP, DC_DECO_DEEPSTOP] {
            let collector = SampleCollector()
            var value = dc_sample_value_t()
            value.deco.type = DC_DECO_DECOSTOP.rawValue
            value.deco.depth = 6
            value.deco.time = 60
            collector.handle(DC_SAMPLE_TIME, time(0))
            collector.handle(DC_SAMPLE_DECO, value)
            value.deco.type = optional.rawValue
            value.deco.depth = 5
            collector.handle(DC_SAMPLE_TIME, time(10))
            collector.handle(DC_SAMPLE_DECO, value)
            collector.finish()

            XCTAssertEqual(collector.profile.first?.decoStop, 6)
            XCTAssertNil(collector.profile.last?.decoStop)
            XCTAssertNil(collector.profile.last?.decoTime)
            XCTAssertNil(collector.profile.last?.ndl)
        }
    }

    /// Intent: Damaged data can make a driver divide by zero. An infinite depth
    /// would ruin every chart and cannot be saved as JSON.
    func testImpossibleDepthsAreIgnored() {
        let collector = SampleCollector()
        var value = dc_sample_value_t()
        for (index, depth) in [10, .infinity, .nan, 12].enumerated() {
            collector.handle(DC_SAMPLE_TIME, time(Double(index * 10)))
            value.depth = depth
            collector.handle(DC_SAMPLE_DEPTH, value)
        }
        collector.finish()
        XCTAssertEqual(collector.profile.map(\.depth), [10, 10, 10, 12])
        XCTAssertEqual(collector.maxDepth, 12)
    }

    /// Intent: A no-stop limit of 0 is a real warning on most computers, but
    /// the Oceans S1 driver sends it for every sample because the computer
    /// gives no limit. Diver would show a whole dive with no time left.
    func testZeroNoStopLimitIsKeptExceptForOceans() {
        func limit(_ family: DeviceConfiguration.DeviceFamily) -> UInt32? {
            let collector = SampleCollector(family: family)
            collector.handle(DC_SAMPLE_TIME, time(0))
            collector.handle(DC_SAMPLE_DECO, dc_sample_value_t()) // NDL, 0
            collector.finish()
            return collector.profile.first?.ndl
        }
        XCTAssertEqual(limit(.shearwaterPetrel), 0)
        XCTAssertNil(limit(.oceansS1))
    }

    /// Intent: Every event a computer can record reaches Diver as its own
    /// kind. One left out is a warning the diver was given and cannot review;
    /// a swapped safety stop would mislabel a required stop as optional.
    func testEachEventTypeProducesItsDiveEvent() {
        let cases: [(parser_sample_event_t, DiveEvent.Kind)] = [
            (SAMPLE_EVENT_DECOSTOP, .decoStop),
            (SAMPLE_EVENT_RBT, .remainingBottomTime),
            (SAMPLE_EVENT_ASCENT, .ascent),
            (SAMPLE_EVENT_CEILING, .ceiling),
            (SAMPLE_EVENT_WORKLOAD, .workload),
            (SAMPLE_EVENT_TRANSMITTER, .transmitter),
            (SAMPLE_EVENT_VIOLATION, .violation),
            (SAMPLE_EVENT_BOOKMARK, .bookmark),
            (SAMPLE_EVENT_SURFACE, .surface),
            (SAMPLE_EVENT_SAFETYSTOP, .safetyStop),
            (SAMPLE_EVENT_GASCHANGE, .gasChange),
            (SAMPLE_EVENT_SAFETYSTOP_VOLUNTARY, .safetyStop),
            (SAMPLE_EVENT_SAFETYSTOP_MANDATORY, .mandatorySafetyStop),
            (SAMPLE_EVENT_DEEPSTOP, .deepStop),
            (SAMPLE_EVENT_CEILING_SAFETYSTOP, .ceilingSafetyStop),
            (SAMPLE_EVENT_FLOOR, .floor),
            (SAMPLE_EVENT_DIVETIME, .diveTime),
            (SAMPLE_EVENT_MAXDEPTH, .maxDepth),
            (SAMPLE_EVENT_OLF, .oxygenLimit),
            (SAMPLE_EVENT_PO2, .po2),
            (SAMPLE_EVENT_AIRTIME, .airTime),
            (SAMPLE_EVENT_RGBM, .rgbm),
            (SAMPLE_EVENT_HEADING, .heading),
            (SAMPLE_EVENT_TISSUELEVEL, .tissueLevel),
            (SAMPLE_EVENT_GASCHANGE2, .gasChange)
        ]
        for (type, expected) in cases {
            let collector = SampleCollector()
            feedSample(collector, time: 0, depth: 2)
            collector.handle(DC_SAMPLE_EVENT, event(type))
            collector.finish()

            XCTAssertEqual(collector.profile.first?.events, [DiveEvent(expected)], "SAMPLE_EVENT raw value \(type.rawValue)")
        }
        XCTAssertEqual(Set(cases.map(\.1)), Set(DiveEvent.Kind.allCases), "Every kind can be produced")
    }

    /// Intent: "Safety stop started" and "safety stop ended" are different
    /// facts, and a chart needs both to draw the stop as a span.
    func testEventKeepsWhetherItBeginsOrEnds() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 5)
        collector.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_SAFETYSTOP, flags: SAMPLE_FLAGS_BEGIN))
        feedSample(collector, time: 180, depth: 5)
        collector.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_SAFETYSTOP, flags: SAMPLE_FLAGS_END))
        collector.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_HEADING, value: 90))
        collector.finish()

        XCTAssertEqual(collector.profile.map(\.events), [
            [DiveEvent(.safetyStop, phase: .begin)],
            [DiveEvent(.safetyStop, phase: .end), DiveEvent(.heading, value: 90)]
        ])
    }

    /// Intent: Choosing between oxygen cells that disagree is a safety
    /// decision, so without a figure from the computer there is no single one.
    func testSinglePPO2IsOnlyGivenWhenItIsUnambiguous() {
        let computer = PPO2Reading(sensor: nil, value: 1.2)
        let first = PPO2Reading(sensor: 0, value: 1.1)
        let second = PPO2Reading(sensor: 1, value: 1.4)

        XCTAssertNil(DiveProfilePoint(time: 0, depth: 0).po2)
        XCTAssertEqual(DiveProfilePoint(time: 0, depth: 0, ppo2Readings: [first]).po2, 1.1)
        XCTAssertNil(DiveProfilePoint(time: 0, depth: 0, ppo2Readings: [first, second]).po2)
        XCTAssertEqual(DiveProfilePoint(time: 0, depth: 0, ppo2Readings: [computer, first, second]).po2, 1.2)
    }

    /// Intent: A transmitter the driver cannot match to a tank is still a
    /// pressure reading, but it must not claim to be tank 4,294,967,295.
    func testPressureFromAnUnidentifiedTankHasNoTankIndex() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        collector.handle(DC_SAMPLE_PRESSURE, pressure(150, tank: .max))
        collector.finish()

        XCTAssertEqual(collector.profile.first?.tankPressures, [TankPressure(tank: nil, pressure: 150)])
    }

    // MARK: - Figures derived from the profile

    /// Intent: The coldest temperature of the dive is often recorded late;
    /// the final sample's reading must count towards the range Diver shows.
    func testTemperatureRangeAndDiveTimeIncludeTheFinalSample() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(20))
        feedSample(collector, time: 10, depth: 8)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(18))
        feedSample(collector, time: 20, depth: 12)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(16))
        collector.finish()

        XCTAssertEqual(collector.minTemperature, 16)
        XCTAssertEqual(collector.maxTemperature, 20)
        XCTAssertEqual(collector.maxTime, 20)
    }

    /// Intent: Gauge and freedive computers can record no temperature at all.
    /// Diver must be able to tell "no data" from a reading — never shown as
    /// infinity or as 0 °C.
    func testNoTemperatureReadingsLeaveTheSummaryUnknown() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        feedSample(collector, time: 10, depth: 5)
        collector.finish()

        XCTAssertNil(collector.minTemperature)
        XCTAssertNil(collector.maxTemperature)
        XCTAssertNil(collector.surfaceTemperature)
    }

    /// Intent: When the computer reports no surface temperature of its own,
    /// the first reading of the dive stands in for it.
    func testSurfaceTemperatureIsTheFirstReading() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 1)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(24))
        feedSample(collector, time: 10, depth: 8)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(22))
        collector.finish()

        XCTAssertEqual(collector.surfaceTemperature, 24)
    }

    /// Intent: 0 °C is a real water temperature on an ice dive. It must be
    /// kept as the surface temperature, not mistaken for "not set yet" and
    /// overwritten by the next reading.
    func testFirstReadingOfZeroIsKeptAsSurfaceTemperature() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 1)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(0))
        feedSample(collector, time: 10, depth: 8)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(1))
        feedSample(collector, time: 20, depth: 12)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(2))
        collector.finish()

        XCTAssertEqual(collector.surfaceTemperature, 0)
        XCTAssertEqual(collector.minTemperature, 0)
        XCTAssertEqual(collector.maxTemperature, 2)
    }

    /// Intent: With a single reading — including a below-zero one in salt
    /// water — minimum, maximum and surface are all that reading.
    func testSingleReadingIsMinimumMaximumAndSurface() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 3)
        collector.handle(DC_SAMPLE_TEMPERATURE, temperature(-1.5))
        collector.finish()

        XCTAssertEqual(collector.minTemperature, -1.5)
        XCTAssertEqual(collector.maxTemperature, -1.5)
        XCTAssertEqual(collector.surfaceTemperature, -1.5)
    }

    /// Intent: Average depth is integrated over the profile, so it is only
    /// right if each depth sits at its own time. 0, 10, 10, 0 m at 10 s steps
    /// averages 200 m·s / 30 s.
    func testAverageDepthOfAKnownProfile() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 0)
        feedSample(collector, time: 10, depth: 10)
        feedSample(collector, time: 20, depth: 10)
        feedSample(collector, time: 30, depth: 0)
        collector.finish()

        XCTAssertEqual(collector.calculateAverageDepth(), 200.0 / 30.0, accuracy: 0.0001)
    }

    // MARK: - Average depth from unusual profiles

    /// Intent: Average depth falls back to the profile for the two thirds of
    /// drivers (Shearwater included) that report no average of their own, and
    /// the profile comes from untrusted bytes. A time that goes backwards must
    /// not count as negative time. 0, 10, 10, 0 m at 0, 10, 5, 20 s: the
    /// backward step is skipped, leaving 50 m·s over 10 s and 75 m·s over 15 s.
    func testAverageDepthSkipsIntervalsWhereTimeGoesBackwards() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 0)
        feedSample(collector, time: 10, depth: 10)
        feedSample(collector, time: 5, depth: 10)
        feedSample(collector, time: 20, depth: 0)
        collector.finish()

        XCTAssertEqual(collector.calculateAverageDepth(), 125.0 / 25.0, accuracy: 0.0001)
    }

    /// Intent: However malformed the timestamps, an average depth can never be
    /// negative. 0, 0, 30 m at 0, 10, 9 s produced about −1.7 m when the
    /// backward step was counted.
    func testAverageDepthIsNeverNegative() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 0)
        feedSample(collector, time: 10, depth: 0)
        feedSample(collector, time: 9, depth: 30)
        collector.finish()

        XCTAssertEqual(collector.calculateAverageDepth(), 0, accuracy: 0.0001)
    }

    /// Intent: If every sample carries the same time, no time elapses to weight
    /// by; the plain mean of the depths is the only sensible answer, not 0 m.
    func testAverageDepthWithNoElapsedTimeIsTheMeanOfTheDepths() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 2)
        feedSample(collector, time: 0, depth: 4)
        feedSample(collector, time: 0, depth: 6)
        collector.finish()

        XCTAssertEqual(collector.calculateAverageDepth(), 4, accuracy: 0.0001)
    }

    /// Intent: A repeated time adds a zero-width interval, which must add
    /// nothing. 0, 10, 20, 20 m at 0, 10, 10, 20 s: 50 m·s over 10 s plus
    /// 200 m·s over 10 s.
    func testAverageDepthIgnoresARepeatedTime() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 0)
        feedSample(collector, time: 10, depth: 10)
        feedSample(collector, time: 10, depth: 20)
        feedSample(collector, time: 20, depth: 20)
        collector.finish()

        XCTAssertEqual(collector.calculateAverageDepth(), 250.0 / 20.0, accuracy: 0.0001)
    }

    /// Intent: A dive with one sample averages to that sample's depth.
    func testAverageDepthOfASingleSampleIsItsDepth() {
        let collector = SampleCollector()
        feedSample(collector, time: 0, depth: 4)
        collector.finish()

        XCTAssertEqual(collector.calculateAverageDepth(), 4)
    }

    /// Intent: A dive with no samples averages to 0 m, matching its maximum
    /// depth, rather than failing.
    func testAverageDepthOfAnEmptyProfileIsZero() {
        let collector = SampleCollector()
        collector.finish()

        XCTAssertEqual(collector.calculateAverageDepth(), 0)
    }
}

// MARK: - Indexed Field Tests

/// Intent: Profile points refer to tanks and gases by position. One entry the
/// driver cannot read must leave a gap, not move the others up, or a
/// tank's pressure is shown against another tank's details.

final class IndexedFieldTests: XCTestCase {

    func testAnUnreadableEntryKeepsItsPlace() {
        let entries = GenericParser.entries(count: 3, placeholder: -1) { $0 == 0 ? nil : Int($0) }
        XCTAssertEqual(entries, [-1, 1, 2])
        XCTAssertEqual(GenericParser.entries(count: 0, placeholder: -1) { Int($0) }, [])
    }

    func testAnUnreadableTankHasNoDetails() {
        let unknown = DiveData.Tank(volume: nil, workingPressure: nil, beginPressure: nil,
                                    endPressure: nil, gasMix: nil, usage: .none)
        XCTAssertEqual(DiveData.Tank(.unknown), unknown)
    }
}
