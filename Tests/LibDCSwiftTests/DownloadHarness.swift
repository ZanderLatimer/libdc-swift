import Foundation
import Clibdivecomputer
import LibDCBridge
import LibDCBridge.CoreBluetoothManagerProtocol

@testable import LibDCSwift

/// Runs the job Diver uses the package for, against a simulated computer:
/// open, download, parse and close.
enum DownloadHarness {

    struct Result {
        var dives: [DiveData]
        var model: UInt32
        var firmware: UInt32
        var serial: UInt32
        /// `nil` if the download finished
        var error: DeviceConfiguration.DeviceError?
    }

    /// What the callback needs, passed through libdivecomputer as a pointer.
    private final class Session {
        var dives: [DiveData] = []
        let device: UnsafeMutablePointer<device_data_t>

        init(device: UnsafeMutablePointer<device_data_t>) {
            self.device = device
        }
    }

    /// - Parameters:
    ///   - computer: The simulated computer
    ///   - name: The name it advertises
    ///   - passes: How many times to download on the one open device; the
    ///     result is the last pass
    ///   - configure: Called with the device once it is open
    static func download(
        from computer: MockBLEManager,
        name: String,
        passes: Int = 1,
        configure: (UnsafeMutablePointer<device_data_t>) -> Void = { _ in }
    ) throws -> Result {
        setBLEManager(computer)
        let device = try DeviceConfiguration.openDevice(
            name: name, deviceAddress: TestDevice.address, family: DC_FAMILY_NULL, model: 0
        )
        defer { DeviceConfiguration.closeDevice(device) }
        configure(device)

        let session = Session(device: device)
        var status = DC_STATUS_SUCCESS
        for _ in 0..<passes {
            session.dives = []
            status = dc_device_foreach(device.pointee.device, { data, size, fingerprint, fingerprintSize, userdata in
                let session = Unmanaged<Session>.fromOpaque(userdata!).takeUnretainedValue()
                guard let (family, model) = DeviceConfiguration.identity(of: session.device),
                      let dive = try? GenericParser.parseDiveData(
                    family: family, model: model,
                    diveNumber: session.dives.count + 1,
                    diveData: data!, dataSize: Int(size),
                    fingerprint: Data(bytes: fingerprint!, count: Int(fingerprintSize)),
                    context: session.device.pointee.context
                ) else { return 0 }
                session.dives.append(dive)
                return 1
            }, Unmanaged.passUnretained(session).toOpaque())
        }
        let devinfo = device.pointee.devinfo
        return Result(dives: session.dives, model: devinfo.model, firmware: devinfo.firmware,
                      serial: devinfo.serial, error: DeviceConfiguration.DeviceError(status: status))
    }
}
