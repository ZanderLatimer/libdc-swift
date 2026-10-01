import XCTest
@testable import LibDCSwift

// MARK: - Sendable Conformance Tests

/// Intent: Diver builds in Swift 6 with the main actor as its default
/// isolation, and libdivecomputer work must run off the main thread. Every
/// parsed value therefore crosses from a background task to the main actor,
/// which Swift 6 only allows for `Sendable` types. This package builds in
/// Swift 5 mode, so its own compiler does not require the conformance — a
/// missing one only shows up as a build failure in Diver (LDC-002).
///
/// The check is made at compile time: `assertSendable` only accepts a
/// `Sendable` type, so removing a conformance stops this file compiling.

final class SendableConformanceTests: XCTestCase {

    /// Compiles only when `T` is `Sendable`.
    private func assertSendable<T: Sendable>(_ type: T.Type) {}

    func testDiveModelsAreSendable() {
        assertSendable(DiveData.self)
        assertSendable(DiveData.Tank.self)
        assertSendable(DiveData.Tank.Usage.self)
        assertSendable(DiveData.DecoStop.self)
        assertSendable(DiveData.Location.self)
        assertSendable(DiveData.DiveMode.self)
        assertSendable(DiveData.DecoModel.self)
        assertSendable(DiveData.DecoModel.DecoType.self)
        assertSendable(DiveProfilePoint.self)
        assertSendable(DiveEvent.self)
        assertSendable(GasMix.self)
    }

    func testDeviceConfigurationTypesAreSendable() {
        assertSendable(DeviceConfiguration.DeviceFamily.self)
        assertSendable(DeviceConfiguration.ComputerModel.self)
    }

    func testSampleDataTypesAreSendable() {
        assertSendable(SampleData.self)
        assertSendable(SampleData.Event.self)
        assertSendable(SampleData.DecoData.self)
    }

    func testParserErrorIsSendable() {
        assertSendable(GenericParser.ParserError.self)
    }
}
