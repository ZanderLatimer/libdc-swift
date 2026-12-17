import XCTest
import Clibdivecomputer
import LibDCBridge

@testable import LibDCSwift

// MARK: - Shearwater Download Tests

/// Intent: A Perdix 2 is the computer Diver is first used with, so the whole
/// download is tested as that computer does it: a list of dives in pages, then
/// each dive compressed and sent in blocks.

final class ShearwaterDownloadTests: XCTestCase {

    override func tearDown() {
        setBLEManager(nil)
        super.tearDown()
    }

    /// A short dive on the given day, with a depth that depends on the day.
    private func dive(_ day: Int) -> SyntheticShearwaterDive {
        var dive = SyntheticShearwaterDive(samples: [
            .init(depth: 5), .init(depth: Double(10 + day)), .init(depth: 4)
        ])
        dive.ticks += UInt32(day * 86_400)
        return dive
    }

    private func download(
        from computer: SimulatedShearwater,
        configure: (UnsafeMutablePointer<device_data_t>) -> Void = { _ in }
    ) throws -> DownloadHarness.Result {
        try DownloadHarness.download(from: computer, name: "Perdix 2", configure: configure)
    }

    func testEveryDiveIsDownloadedAndParsed() throws {
        let dives = [3, 2, 1].map(dive)
        let computer = SimulatedShearwater(dives: dives)
        let result = try download(from: computer)

        XCTAssertNil(result.error)
        XCTAssertEqual(result.model, 11)
        XCTAssertEqual(result.firmware, 84)
        XCTAssertEqual(result.serial, 0x12345678)
        XCTAssertEqual(computer.closeCount, 1)
        XCTAssertEqual(result.dives.map(\.fingerprint), dives.map(\.fingerprint))
        XCTAssertEqual(result.dives.map { $0.profile.map(\.depth) }, [[5, 13, 4], [5, 12, 4], [5, 11, 4]])
    }

    /// Intent: The computer lists its dives 48 to a page. Stopping at the first
    /// page would lose everything older without any error.
    func testDivesBeyondTheFirstPageAreDownloaded() throws {
        for count in [SimulatedShearwater.entriesPerPage, SimulatedShearwater.entriesPerPage + 2] {
            let dives = (0..<count).reversed().map(dive)
            let result = try download(from: SimulatedShearwater(dives: dives, notificationSize: 180))
            XCTAssertNil(result.error)
            XCTAssertEqual(result.dives.map(\.fingerprint), dives.map(\.fingerprint))
        }
    }

    /// Intent: A long dive is sent in more than 255 blocks. The block number is
    /// one byte, so it starts again from 0 part way through.
    func testALongDiveArrivesWhole() throws {
        var long = dive(1)
        long.samples = (0..<4000).map { (index: Int) -> SyntheticShearwaterDive.Sample in
            var sample = SyntheticShearwaterDive.Sample(depth: Double(index * 7 % 400) / 10)
            sample.temperature = Int8(index % 30)
            sample.tank1 = UInt16(index * 13 % 1500)
            sample.cns = UInt8(index % 100)
            sample.timeToSurface = UInt16(index * 31 % 900)
            return sample
        }
        XCTAssertGreaterThan(SimulatedShearwater.compressed(long.bytes).count, 256 * 144)

        let result = try download(from: SimulatedShearwater(dives: [long], notificationSize: 180))
        XCTAssertNil(result.error)
        XCTAssertEqual(result.dives.first?.profile.map(\.depth), long.samples.map(\.depth))
    }

    /// Intent: Two byte values mark the structure of a message and are replaced
    /// when they occur in a dive. Mistaking one for the other ruins the dive.
    func testReservedBytesInsideADiveSurvive() throws {
        var awkward = dive(1)
        awkward.ticks = 0x65C0_DB01
        awkward.samples = [.init(depth: 19.2), .init(depth: 21.9), .init(depth: 19.2, tank1: 0xC0DB)]
        for notificationSize in [3, 20, 180] {
            let result = try download(from: SimulatedShearwater(dives: [awkward], notificationSize: notificationSize))
            XCTAssertNil(result.error)
            XCTAssertEqual(result.dives.first?.fingerprint, Data([0x65, 0xC0, 0xDB, 0x01]))
            XCTAssertEqual(result.dives.first?.profile.map(\.depth), [19.2, 21.9, 19.2])
        }
    }

    func testDownloadStopsAtTheKnownFingerprint() throws {
        let computer = SimulatedShearwater(dives: [3, 2, 1].map(dive))
        let result = try download(from: computer) { device in
            device.pointee.lookup_fingerprint = { _, _, _, size in
                // The second dive
                let ticks = (UInt32(1_700_000_000) + 2 * 86_400).bigEndian
                let buffer = malloc(4)!
                withUnsafeBytes(of: ticks) { buffer.copyMemory(from: $0.baseAddress!, byteCount: 4) }
                size!.pointee = 4
                return buffer.assumingMemoryBound(to: UInt8.self)
            }
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.dives.map(\.fingerprint), [dive(3).fingerprint])
        XCTAssertEqual(computer.divesRequested, 1)
    }

    // MARK: - Deleted dives

    /// Intent: A dive deleted on the computer stays in its list, marked. It must
    /// not be downloaded.
    func testDeletedDivesAreNotDownloaded() throws {
        let computer = SimulatedShearwater([.init(dive: dive(2)), .init(dive: dive(1), isDeleted: true)])
        let result = try download(from: computer)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.dives.map(\.fingerprint), [dive(2).fingerprint])
    }

    /// Intent: Deleting one dive must not hide another. Each deleted dive makes
    /// the driver leave out the oldest dive of the page, with no error, and once
    /// a newer dive is stored Diver never asks for it again.
    func testDeletingADiveDoesNotHideAnother() throws {
        let computer = SimulatedShearwater([
            .init(dive: dive(3)), .init(dive: dive(2), isDeleted: true), .init(dive: dive(1))
        ])
        let result = try download(from: computer)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.dives.map(\.fingerprint), [dive(3).fingerprint, dive(1).fingerprint])
    }

    /// Intent: The same across pages, wherever the deleted dives are: at the
    /// start, the end, or either side of a page break. The only dives missing
    /// may be the deleted ones.
    func testOnlyDeletedDivesAreMissing() throws {
        let page = SimulatedShearwater.entriesPerPage
        let days = Array((0..<page * 2 + 5).reversed())
        for deleted: Set<Int> in [[0], [1, 2, 3], [page - 1], [page - 1, page], [page, page * 2 + 4], Set(0..<page)] {
            let entries = days.enumerated().map {
                SimulatedShearwater.Entry(dive: dive($0.element), isDeleted: deleted.contains($0.offset))
            }
            let result = try download(from: SimulatedShearwater(entries, notificationSize: 180))
            XCTAssertNil(result.error)
            let kept = days.enumerated().filter { !deleted.contains($0.offset) }.map { dive($0.element).fingerprint }
            XCTAssertEqual(result.dives.map(\.fingerprint), kept, "Deleted: \(deleted.sorted())")
        }
    }

    // MARK: - Interrupted downloads

    /// Intent: Half a dive must not be stored as if it were whole, and the ones
    /// already received must be kept.
    func testDroppedConnectionKeepsOnlyWholeDives() throws {
        let long = diveOfSeveralBlocks
        let computer = SimulatedShearwater(dives: [dive(2), long])
        computer.dropsAtDive = 1
        let result = try download(from: computer)
        XCTAssertEqual(result.error, .io)
        XCTAssertEqual(result.dives.map(\.fingerprint), [dive(2).fingerprint])
        XCTAssertEqual(computer.closeCount, 1)
    }

    private var diveOfSeveralBlocks: SyntheticShearwaterDive {
        var dive = dive(1)
        dive.samples = (0..<100).map { (index: Int) -> SyntheticShearwaterDive.Sample in
            .init(depth: Double(index * 7 % 30), temperature: Int8(index % 20))
        }
        return dive
    }

    func testBlocksOutOfOrderFailTheDownload() throws {
        let long = diveOfSeveralBlocks
        let computer = SimulatedShearwater(dives: [long])
        computer.misnumbersDive = 0
        let result = try download(from: computer)
        XCTAssertEqual(result.error, .protocolError)
        XCTAssertTrue(result.dives.isEmpty)
    }
}
