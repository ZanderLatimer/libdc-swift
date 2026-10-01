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

    /// Intent: If the parser can't be created for a given family/model/data
    /// combination, it must throw parserCreationFailed — not crash.
    func testParserCreationFailsGracefullyWithGarbageData() {
        let garbage = Data([0xDE, 0xAD, 0xBE, 0xEF])

        XCTAssertThrowsError(
            try GenericParser.parseDiveData(
                family: .shearwaterPetrel,
                model: 11,
                diveNumber: 1,
                diveData: [UInt8](garbage),
                dataSize: garbage.count,
                context: nil
            )
        ) { error in
            guard let parserError = error as? GenericParser.ParserError else {
                XCTFail("Expected ParserError, got \(type(of: error))")
                return
            }
            // Should fail at parser creation (no context) or datetime retrieval
            switch parserError {
            case .parserCreationFailed, .datetimeRetrievalFailed:
                break // Expected
            default:
                XCTFail("Expected parserCreationFailed or datetimeRetrievalFailed, got \(parserError)")
            }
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

    private func event(_ type: parser_sample_event_t) -> dc_sample_value_t {
        var value = dc_sample_value_t()
        value.event.type = type.rawValue
        return value
    }

    /// Feeds one sample (a time reading followed by a depth reading) to the
    /// collector.
    private func feedSample(_ wrapper: GenericParser.SampleDataWrapper, time seconds: Double, depth metres: Double) {
        wrapper.handle(DC_SAMPLE_TIME, time(seconds))
        wrapper.handle(DC_SAMPLE_DEPTH, depth(metres))
    }

    // MARK: - Readings belong to their own sample

    /// Intent: The depth, temperature and pressure a computer recorded at 10 s
    /// must be plotted at 10 s, not at the next sample's time.
    func testReadingsAfterATimeReadingAppearOnThatTimesPoint() {
        let wrapper = GenericParser.SampleDataWrapper()
        wrapper.handle(DC_SAMPLE_TIME, time(0))
        wrapper.handle(DC_SAMPLE_DEPTH, depth(3))
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(22))
        wrapper.handle(DC_SAMPLE_PRESSURE, pressure(200))
        wrapper.handle(DC_SAMPLE_TIME, time(10))
        wrapper.handle(DC_SAMPLE_DEPTH, depth(6))
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(21))
        wrapper.handle(DC_SAMPLE_PRESSURE, pressure(195))
        wrapper.finish()

        let profile = wrapper.data.profile
        XCTAssertEqual(profile.count, 2)
        guard profile.count == 2 else { return }
        XCTAssertEqual(profile[0].time, 0)
        XCTAssertEqual(profile[0].depth, 3)
        XCTAssertEqual(profile[0].temperature, 22)
        XCTAssertEqual(profile[0].pressure, 200)
        XCTAssertEqual(profile[1].time, 10)
        XCTAssertEqual(profile[1].depth, 6)
        XCTAssertEqual(profile[1].temperature, 21)
        XCTAssertEqual(profile[1].pressure, 195)
    }

    /// Intent: A dive profile that starts at 0 m when the computer recorded
    /// 1.5 m misdraws the descent.
    func testFirstPointCarriesTheFirstSamplesDepth() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 1.5)
        feedSample(wrapper, time: 10, depth: 4)
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.first?.depth, 1.5)
    }

    /// Intent: The final sample — usually the surfacing — must not be dropped
    /// from the profile.
    func testFinishWritesOutTheLastSample() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 2)
        feedSample(wrapper, time: 10, depth: 5)
        feedSample(wrapper, time: 20, depth: 0.5)
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.last?.time, 20)
        XCTAssertEqual(wrapper.data.profile.last?.depth, 0.5)
    }

    /// Intent: One recorded sample is one point on the chart — no extras and
    /// none missing.
    func testEachSampleProducesExactlyOnePoint() {
        let wrapper = GenericParser.SampleDataWrapper()
        for index in 0..<5 {
            feedSample(wrapper, time: Double(index) * 10, depth: Double(index))
        }
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.map(\.time), [0, 10, 20, 30, 40])
        XCTAssertEqual(wrapper.data.profile.map(\.depth), [0, 1, 2, 3, 4])
    }

    // MARK: - Events

    /// Intent: An event such as a bookmark is a marker on an existing sample.
    /// It must not add a second point with the same time, which makes a line
    /// chart double back on itself.
    func testEventAttachesToItsSampleWithoutAddingAPoint() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 2)
        wrapper.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_BOOKMARK))
        feedSample(wrapper, time: 10, depth: 4)
        wrapper.finish()

        let profile = wrapper.data.profile
        XCTAssertEqual(profile.count, 2)
        guard profile.count == 2 else { return }
        XCTAssertEqual(profile[0].events, [.bookmark])
        XCTAssertEqual(profile[1].events, [])
    }

    /// Intent: A computer can raise several warnings in one sample; all of
    /// them must reach Diver, in the order they were recorded.
    func testSeveralEventsInOneSampleAllAttachInOrder() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 2)
        wrapper.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_BOOKMARK))
        wrapper.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_ASCENT))
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.count, 1)
        XCTAssertEqual(wrapper.data.profile.first?.events, [.bookmark, .ascent])
    }

    /// Intent: Event types the package does not represent are ignored rather
    /// than turned into an empty, duplicate point.
    func testUnmappedEventAddsNeitherAPointNorAnEvent() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 2)
        wrapper.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_SURFACE))
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.count, 1)
        XCTAssertEqual(wrapper.data.profile.first?.events, [])
    }

    /// Intent: No driver checked sends an event before the first time
    /// reading, but if one does it belongs to the first sample — it must
    /// neither be lost nor create a stray point at 0 s.
    func testEventBeforeTheFirstTimeReadingAttachesToTheFirstPoint() {
        let wrapper = GenericParser.SampleDataWrapper()
        wrapper.handle(DC_SAMPLE_EVENT, event(SAMPLE_EVENT_BOOKMARK))
        feedSample(wrapper, time: 0, depth: 2)
        feedSample(wrapper, time: 10, depth: 4)
        wrapper.finish()

        let profile = wrapper.data.profile
        XCTAssertEqual(profile.count, 2)
        XCTAssertEqual(profile.first?.events, [.bookmark])
    }

    // MARK: - Behaviour the change must keep

    /// Intent: Uwatec computers only send a temperature when it changes, so a
    /// sample without one must carry the last known value forward.
    func testReadingNotRepeatedBySampleCarriesForward() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 5)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(20))
        feedSample(wrapper, time: 10, depth: 6)
        feedSample(wrapper, time: 20, depth: 6)
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.map(\.temperature), [20, 20, 20])
    }

    /// Intent: A dive with no samples yields an empty profile, not a single
    /// point at 0 s and 0 m.
    func testNoReadingsProducesAnEmptyProfile() {
        let wrapper = GenericParser.SampleDataWrapper()
        wrapper.finish()

        XCTAssertTrue(wrapper.data.profile.isEmpty)
    }

    /// Intent: Finishing twice must not duplicate the final point.
    func testFinishTwiceDoesNotDuplicateTheLastPoint() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 2)
        feedSample(wrapper, time: 10, depth: 4)
        wrapper.finish()
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.map(\.time), [0, 10])
    }

    /// Intent: A reading that arrives before the first time reading belongs
    /// to the first sample, the same as an event does.
    func testReadingBeforeTheFirstTimeReadingBelongsToTheFirstPoint() {
        let wrapper = GenericParser.SampleDataWrapper()
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(23))
        feedSample(wrapper, time: 0, depth: 1)
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.count, 1)
        XCTAssertEqual(wrapper.data.profile.first?.temperature, 23)
    }

    /// Intent: Drivers report time in milliseconds; profile times are seconds.
    /// Shearwater samples every 10 s, but other computers sample at fractions
    /// of a second.
    func testTimeIsConvertedFromMilliseconds() {
        let wrapper = GenericParser.SampleDataWrapper()
        var value = dc_sample_value_t()
        value.time = 2500
        wrapper.handle(DC_SAMPLE_TIME, value)
        wrapper.finish()

        XCTAssertEqual(wrapper.data.profile.first?.time, 2.5)
    }

    // MARK: - Reading and event mapping

    /// Intent: Every sensor reading a computer records must reach the profile
    /// point unchanged. CNS arrives as a fraction and is shown as a
    /// percentage.
    func testSensorReadingsReachThePoint() {
        let wrapper = GenericParser.SampleDataWrapper()
        wrapper.handle(DC_SAMPLE_TIME, time(0))
        var value = dc_sample_value_t()
        value.ppo2.sensor = 0
        value.ppo2.value = 1.2
        wrapper.handle(DC_SAMPLE_PPO2, value)
        value = dc_sample_value_t()
        value.setpoint = 1.3
        wrapper.handle(DC_SAMPLE_SETPOINT, value)
        value = dc_sample_value_t()
        value.cns = 0.25
        wrapper.handle(DC_SAMPLE_CNS, value)
        value = dc_sample_value_t()
        value.gasmix = 2
        wrapper.handle(DC_SAMPLE_GASMIX, value)
        value = dc_sample_value_t()
        value.rbt = 45
        wrapper.handle(DC_SAMPLE_RBT, value)
        value = dc_sample_value_t()
        value.heartbeat = 72
        wrapper.handle(DC_SAMPLE_HEARTBEAT, value)
        value = dc_sample_value_t()
        value.bearing = 270
        wrapper.handle(DC_SAMPLE_BEARING, value)
        wrapper.finish()

        guard let point = wrapper.data.profile.first else {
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
        let wrapper = GenericParser.SampleDataWrapper()
        var value = dc_sample_value_t()
        wrapper.handle(DC_SAMPLE_TIME, time(0))
        value.deco.type = DC_DECO_NDL.rawValue
        value.deco.time = 600
        value.deco.depth = 0
        value.deco.tts = 0
        wrapper.handle(DC_SAMPLE_DECO, value)
        wrapper.handle(DC_SAMPLE_TIME, time(10))
        value.deco.type = DC_DECO_DECOSTOP.rawValue
        value.deco.time = 120
        value.deco.depth = 6
        value.deco.tts = 300
        wrapper.handle(DC_SAMPLE_DECO, value)
        wrapper.finish()

        let profile = wrapper.data.profile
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

    /// Intent: Each libdivecomputer event type the package represents maps to
    /// its own `DiveEvent`; a swapped mandatory flag on safety stops would
    /// mislabel a required stop as optional.
    func testEachMappedEventTypeProducesItsDiveEvent() {
        let cases: [(parser_sample_event_t, DiveEvent)] = [
            (SAMPLE_EVENT_ASCENT, .ascent),
            (SAMPLE_EVENT_VIOLATION, .violation),
            (SAMPLE_EVENT_DECOSTOP, .decoStop),
            (SAMPLE_EVENT_GASCHANGE, .gasChange),
            (SAMPLE_EVENT_BOOKMARK, .bookmark),
            (SAMPLE_EVENT_SAFETYSTOP, .safetyStop(mandatory: false)),
            (SAMPLE_EVENT_SAFETYSTOP_MANDATORY, .safetyStop(mandatory: true)),
            (SAMPLE_EVENT_CEILING, .ceiling),
            (SAMPLE_EVENT_DEEPSTOP, .deepStop)
        ]
        for (type, expected) in cases {
            let wrapper = GenericParser.SampleDataWrapper()
            feedSample(wrapper, time: 0, depth: 2)
            wrapper.handle(DC_SAMPLE_EVENT, event(type))
            wrapper.finish()

            XCTAssertEqual(wrapper.data.profile.first?.events, [expected], "SAMPLE_EVENT raw value \(type.rawValue)")
        }
    }

    // MARK: - Figures derived from the profile

    /// Intent: The coldest temperature of the dive is often recorded late;
    /// the final sample's reading must count towards the range Diver shows.
    func testTemperatureRangeAndDiveTimeIncludeTheFinalSample() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 2)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(20))
        feedSample(wrapper, time: 10, depth: 8)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(18))
        feedSample(wrapper, time: 20, depth: 12)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(16))
        wrapper.finish()

        XCTAssertEqual(wrapper.data.tempMinimum, 16)
        XCTAssertEqual(wrapper.data.tempMaximum, 20)
        XCTAssertEqual(wrapper.data.maxTime, 20)
    }

    /// Intent: Gauge and freedive computers can record no temperature at all.
    /// Diver must be able to tell "no data" from a reading — never shown as
    /// infinity or as 0 °C.
    func testNoTemperatureReadingsLeaveTheSummaryUnknown() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 2)
        feedSample(wrapper, time: 10, depth: 5)
        wrapper.finish()

        XCTAssertNil(wrapper.data.tempMinimum)
        XCTAssertNil(wrapper.data.tempMaximum)
        XCTAssertNil(wrapper.data.tempSurface)
    }

    /// Intent: When the computer reports no surface temperature of its own,
    /// the first reading of the dive stands in for it.
    func testSurfaceTemperatureIsTheFirstReading() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 1)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(24))
        feedSample(wrapper, time: 10, depth: 8)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(22))
        wrapper.finish()

        XCTAssertEqual(wrapper.data.tempSurface, 24)
    }

    /// Intent: 0 °C is a real water temperature on an ice dive. It must be
    /// kept as the surface temperature, not mistaken for "not set yet" and
    /// overwritten by the next reading.
    func testFirstReadingOfZeroIsKeptAsSurfaceTemperature() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 1)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(0))
        feedSample(wrapper, time: 10, depth: 8)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(1))
        feedSample(wrapper, time: 20, depth: 12)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(2))
        wrapper.finish()

        XCTAssertEqual(wrapper.data.tempSurface, 0)
        XCTAssertEqual(wrapper.data.tempMinimum, 0)
        XCTAssertEqual(wrapper.data.tempMaximum, 2)
    }

    /// Intent: With a single reading — including a below-zero one in salt
    /// water — minimum, maximum and surface are all that reading.
    func testSingleReadingIsMinimumMaximumAndSurface() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 3)
        wrapper.handle(DC_SAMPLE_TEMPERATURE, temperature(-1.5))
        wrapper.finish()

        XCTAssertEqual(wrapper.data.tempMinimum, -1.5)
        XCTAssertEqual(wrapper.data.tempMaximum, -1.5)
        XCTAssertEqual(wrapper.data.tempSurface, -1.5)
    }

    /// Intent: Average depth is integrated over the profile, so it is only
    /// right if each depth sits at its own time. 0, 10, 10, 0 m at 10 s steps
    /// averages 200 m·s / 30 s.
    func testAverageDepthOfAKnownProfile() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 0)
        feedSample(wrapper, time: 10, depth: 10)
        feedSample(wrapper, time: 20, depth: 10)
        feedSample(wrapper, time: 30, depth: 0)
        wrapper.finish()

        XCTAssertEqual(wrapper.calculateAverageDepth(), 200.0 / 30.0, accuracy: 0.0001)
    }

    // MARK: - Average depth from unusual profiles

    /// Intent: Average depth falls back to the profile for the two thirds of
    /// drivers (Shearwater included) that report no average of their own, and
    /// the profile comes from untrusted bytes. A time that goes backwards must
    /// not count as negative time. 0, 10, 10, 0 m at 0, 10, 5, 20 s: the
    /// backward step is skipped, leaving 50 m·s over 10 s and 75 m·s over 15 s.
    func testAverageDepthSkipsIntervalsWhereTimeGoesBackwards() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 0)
        feedSample(wrapper, time: 10, depth: 10)
        feedSample(wrapper, time: 5, depth: 10)
        feedSample(wrapper, time: 20, depth: 0)
        wrapper.finish()

        XCTAssertEqual(wrapper.calculateAverageDepth(), 125.0 / 25.0, accuracy: 0.0001)
    }

    /// Intent: However malformed the timestamps, an average depth can never be
    /// negative. 0, 0, 30 m at 0, 10, 9 s produced about −1.7 m when the
    /// backward step was counted.
    func testAverageDepthIsNeverNegative() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 0)
        feedSample(wrapper, time: 10, depth: 0)
        feedSample(wrapper, time: 9, depth: 30)
        wrapper.finish()

        XCTAssertEqual(wrapper.calculateAverageDepth(), 0, accuracy: 0.0001)
    }

    /// Intent: If every sample carries the same time, no time elapses to weight
    /// by; the plain mean of the depths is the only sensible answer, not 0 m.
    func testAverageDepthWithNoElapsedTimeIsTheMeanOfTheDepths() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 2)
        feedSample(wrapper, time: 0, depth: 4)
        feedSample(wrapper, time: 0, depth: 6)
        wrapper.finish()

        XCTAssertEqual(wrapper.calculateAverageDepth(), 4, accuracy: 0.0001)
    }

    /// Intent: A repeated time adds a zero-width interval, which must add
    /// nothing. 0, 10, 20, 20 m at 0, 10, 10, 20 s: 50 m·s over 10 s plus
    /// 200 m·s over 10 s.
    func testAverageDepthIgnoresARepeatedTime() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 0)
        feedSample(wrapper, time: 10, depth: 10)
        feedSample(wrapper, time: 10, depth: 20)
        feedSample(wrapper, time: 20, depth: 20)
        wrapper.finish()

        XCTAssertEqual(wrapper.calculateAverageDepth(), 250.0 / 20.0, accuracy: 0.0001)
    }

    /// Intent: A dive with one sample averages to that sample's depth.
    func testAverageDepthOfASingleSampleIsItsDepth() {
        let wrapper = GenericParser.SampleDataWrapper()
        feedSample(wrapper, time: 0, depth: 4)
        wrapper.finish()

        XCTAssertEqual(wrapper.calculateAverageDepth(), 4)
    }

    /// Intent: A dive with no samples averages to 0 m, matching its maximum
    /// depth, rather than failing.
    func testAverageDepthOfAnEmptyProfileIsZero() {
        let wrapper = GenericParser.SampleDataWrapper()
        wrapper.finish()

        XCTAssertEqual(wrapper.calculateAverageDepth(), 0)
    }
}
