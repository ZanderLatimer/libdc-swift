import Foundation
import CoreBluetooth
import Clibdivecomputer
import LibDCBridge

public enum DeviceConfiguration {

    // MARK: - Device Family

    /// Represents the family of dive computers that support BLE communication.
    public enum DeviceFamily: String, Codable, CaseIterable, Sendable {
        case suuntoEonSteel
        case shearwaterPetrel
        case hwOstc3
        case uwatecSmart
        case oceanicAtom2
        case pelagicI330R
        case maresIconHD
        case deepsixExcursion
        case deepbluCosmiq
        case oceansS1
        case mcleanExtreme
        case divesoftFreedom
        case cressiGoa
        case diveSystem
        case halcyonSymbios

        /// Converts the Swift enum to libdivecomputer's dc_family_t type.
        public var asDCFamily: dc_family_t {
            switch self {
            case .suuntoEonSteel: return DC_FAMILY_SUUNTO_EONSTEEL
            case .shearwaterPetrel: return DC_FAMILY_SHEARWATER_PETREL
            case .hwOstc3: return DC_FAMILY_HW_OSTC3
            case .uwatecSmart: return DC_FAMILY_UWATEC_SMART
            case .oceanicAtom2: return DC_FAMILY_OCEANIC_ATOM2
            case .pelagicI330R: return DC_FAMILY_PELAGIC_I330R
            case .maresIconHD: return DC_FAMILY_MARES_ICONHD
            case .deepsixExcursion: return DC_FAMILY_DEEPSIX_EXCURSION
            case .deepbluCosmiq: return DC_FAMILY_DEEPBLU_COSMIQ
            case .oceansS1: return DC_FAMILY_OCEANS_S1
            case .mcleanExtreme: return DC_FAMILY_MCLEAN_EXTREME
            case .divesoftFreedom: return DC_FAMILY_DIVESOFT_FREEDOM
            case .cressiGoa: return DC_FAMILY_CRESSI_GOA
            case .diveSystem: return DC_FAMILY_DIVESYSTEM_IDIVE
            case .halcyonSymbios: return DC_FAMILY_HALCYON_SYMBIOS
            }
        }

        /// Creates a DeviceFamily instance from libdivecomputer's dc_family_t type.
        public init?(dcFamily: dc_family_t) {
            switch dcFamily {
            case DC_FAMILY_SUUNTO_EONSTEEL: self = .suuntoEonSteel
            case DC_FAMILY_SHEARWATER_PETREL: self = .shearwaterPetrel
            case DC_FAMILY_HW_OSTC3: self = .hwOstc3
            case DC_FAMILY_UWATEC_SMART: self = .uwatecSmart
            case DC_FAMILY_OCEANIC_ATOM2: self = .oceanicAtom2
            case DC_FAMILY_PELAGIC_I330R: self = .pelagicI330R
            case DC_FAMILY_MARES_ICONHD: self = .maresIconHD
            case DC_FAMILY_DEEPSIX_EXCURSION: self = .deepsixExcursion
            case DC_FAMILY_DEEPBLU_COSMIQ: self = .deepbluCosmiq
            case DC_FAMILY_OCEANS_S1: self = .oceansS1
            case DC_FAMILY_MCLEAN_EXTREME: self = .mcleanExtreme
            case DC_FAMILY_DIVESOFT_FREEDOM: self = .divesoftFreedom
            case DC_FAMILY_CRESSI_GOA: self = .cressiGoa
            case DC_FAMILY_DIVESYSTEM_IDIVE: self = .diveSystem
            case DC_FAMILY_HALCYON_SYMBIOS: self = .halcyonSymbios
            default: return nil
            }
        }
    }

    // MARK: - Supported Models

    /// A dive computer product. Several products can share a family and model
    /// number, so the name is part of a model's identity.
    public struct ComputerModel: Identifiable, Hashable, Sendable {
        public let name: String
        public let family: DeviceFamily
        public let modelID: UInt32

        /// Stable across launches: equal models have equal identifiers.
        public var id: String { "\(family.rawValue)/\(modelID)/\(name)" }

        public init(name: String, family: DeviceFamily, modelID: UInt32) {
            self.name = name
            self.family = family
            self.modelID = modelID
        }
    }

    /// Every product libdivecomputer can reach over Bluetooth LE, in its own
    /// order, which groups products by brand. Read from its descriptor table,
    /// so it cannot drift from what the drivers support. A product listed
    /// under several model numbers appears once, with the first.
    public static let supportedModels: [ComputerModel] = {
        var iterator: OpaquePointer?
        guard dc_descriptor_iterator_new(&iterator, nil) == DC_STATUS_SUCCESS else { return [] }
        defer { dc_iterator_free(iterator) }

        var models: [ComputerModel] = []
        var names: Set<String> = []
        var descriptor: OpaquePointer?
        while dc_iterator_next(iterator, &descriptor) == DC_STATUS_SUCCESS {
            guard let current = descriptor else { continue }
            defer { dc_descriptor_free(current) }

            guard dc_descriptor_get_transports(current) & DC_TRANSPORT_BLE.rawValue != 0,
                  let family = DeviceFamily(dcFamily: dc_descriptor_get_type(current)),
                  let vendor = dc_descriptor_get_vendor(current),
                  let product = dc_descriptor_get_product(current) else { continue }

            let name = "\(String(cString: vendor)) \(String(cString: product))".trimmingCharacters(in: .whitespaces)
            guard names.insert(name).inserted else { continue }
            models.append(ComputerModel(name: name, family: family, modelID: dc_descriptor_get_model(current)))
        }
        return models
    }()

    // MARK: - Known BLE Service UUIDs

    /// The Bluetooth services dive computers advertise, for filtering a scan.
    /// Built on each access because `CBUUID` is not `Sendable`, so a stored
    /// array could not be shared safely between threads.
    public static var knownServiceUUIDs: [CBUUID] { [
        CBUUID(string: "0000fefb-0000-1000-8000-00805f9b34fb"), // Heinrichs-Weikamp Telit/Stollmann
        CBUUID(string: "2456e1b9-26e2-8f83-e744-f34f01e9d701"), // Heinrichs-Weikamp U-Blox
        CBUUID(string: "544e326b-5b72-c6b0-1c46-41c1bc448118"), // Mares BlueLink Pro
        CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dc10b8"), // Cressi
        CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e"), // Nordic Semi UART
        CBUUID(string: "98ae7120-e62e-11e3-badd-0002a5d5c51b"), // Suunto EON Steel/Core
        CBUUID(string: "cb3c4555-d670-4670-bc20-b61dbc851e9a"), // Pelagic i770R/i200C
        CBUUID(string: "ca7b0001-f785-4c38-b599-c7c5fbadb034"), // Pelagic i330R/DSX
        CBUUID(string: "fdcdeaaa-295d-470e-bf15-04217b7aa0a0"), // ScubaPro G2/G3
        CBUUID(string: "fe25c237-0ece-443c-b0aa-e02033e7029d"), // Shearwater Perdix/Teric
        CBUUID(string: "0000fcef-0000-1000-8000-00805f9b34fb"), // Divesoft Freedom
        CBUUID(string: "00000001-8c3b-4f2c-a59e-8c08224f3253")  // Halcyon Symbios
    ] }

    // MARK: - Descriptor Lookup

    /// Identifies a BLE device from its advertised name using libdivecomputer's descriptor system.
    public static func fromName(_ name: String) -> (family: DeviceFamily, model: UInt32)? {
        var descriptor: OpaquePointer?
        let rc = find_descriptor_by_name(&descriptor, name)

        guard rc == DC_STATUS_SUCCESS, let desc = descriptor else { return nil }

        let family = dc_descriptor_get_type(desc)
        let model = dc_descriptor_get_model(desc)

        guard let deviceFamily = DeviceFamily(dcFamily: family) else {
            dc_descriptor_free(desc)
            return nil
        }

        dc_descriptor_free(desc)
        return (deviceFamily, model)
    }

    /// Returns a human-readable "Vendor Product" display name for a device.
    public static func getDeviceDisplayName(from name: String) -> String {
        guard let cString = get_formatted_device_name(name) else { return name }
        defer { free(cString) }
        return String(cString: cString)
    }

    // MARK: - Device Errors

    /// Why opening or closing a dive computer failed.
    ///
    /// Each case corresponds to a libdivecomputer `dc_status_t` failure, so a
    /// consumer can tell the user what went wrong without importing the C
    /// library.
    public enum DeviceError: Error, Sendable, Equatable {
        /// The device, or the operation requested of it, is not supported.
        case unsupported
        /// An argument was invalid. Includes opening a device before a BLE
        /// manager has been injected with `setBLEManager`.
        case invalidArguments
        /// Memory could not be allocated.
        case outOfMemory
        /// The device could not be found.
        case noDevice
        /// Access to the device was denied.
        case noAccess
        /// The connection failed or dropped.
        case io
        /// The device did not respond in time.
        case timeout
        /// The device sent something the driver did not expect.
        case protocolError
        /// Data from the device was in an unexpected format.
        case dataFormat
        /// The operation was cancelled.
        case cancelled
        /// A status this package does not recognise, with its raw value.
        case other(Int32)

        /// Maps a libdivecomputer status to an error, or `nil` for
        /// `DC_STATUS_SUCCESS` and `DC_STATUS_DONE`, which are not failures.
        /// Use it for statuses returned directly by libdivecomputer, such as
        /// from `dc_device_foreach`.
        public init?(status: dc_status_t) {
            switch status {
            case DC_STATUS_SUCCESS, DC_STATUS_DONE: return nil
            case DC_STATUS_UNSUPPORTED: self = .unsupported
            case DC_STATUS_INVALIDARGS: self = .invalidArguments
            case DC_STATUS_NOMEMORY: self = .outOfMemory
            case DC_STATUS_NODEVICE: self = .noDevice
            case DC_STATUS_NOACCESS: self = .noAccess
            case DC_STATUS_IO: self = .io
            case DC_STATUS_TIMEOUT: self = .timeout
            case DC_STATUS_PROTOCOL: self = .protocolError
            case DC_STATUS_DATAFORMAT: self = .dataFormat
            case DC_STATUS_CANCELLED: self = .cancelled
            default: self = .other(status.rawValue)
            }
        }
    }

    // MARK: - Device Opening

    /// Opens a BLE connection to a dive computer via libdivecomputer.
    ///
    /// The caller must have already injected a BLE manager via `setBLEManager()`
    /// and ensured the peripheral is connected at the CoreBluetooth level.
    /// Blocks while the connection is set up; call off the main thread.
    ///
    /// The returned pointer is not `Sendable`. Open, download with
    /// `dc_device_foreach`, and close from the same task. To stop it from
    /// elsewhere, such as a Cancel button, keep the `DeviceCancellation`.
    ///
    /// - Parameters:
    ///   - name: The advertised name. Some drivers need it to connect.
    ///   - family: The stored family, or `DC_FAMILY_NULL` to identify the
    ///     device by name
    ///   - cancellation: Stops the open, and any later operation on the device,
    ///     when cancelled. The operation then fails with `.cancelled`.
    /// - Returns: An allocated `device_data_t`. Release it with `closeDevice(_:)`.
    /// - Throws: `DeviceError` describing why the device could not be opened.
    public static func openDevice(
        name: String,
        deviceAddress: String,
        family: dc_family_t,
        model: UInt32,
        cancellation: DeviceCancellation? = nil
    ) throws -> UnsafeMutablePointer<device_data_t> {
        var deviceData: UnsafeMutablePointer<device_data_t>?

        // Balanced below on failure and by closeDevice on success
        let token = cancellation.map { Unmanaged.passRetained($0) }
        let status = open_ble_device_with_identification(
            &deviceData,
            name,
            deviceAddress,
            family,
            model,
            token == nil ? nil : { userdata in
                guard let userdata else { return 0 }
                return Unmanaged<DeviceCancellation>.fromOpaque(userdata).takeUnretainedValue().isCancelled ? 1 : 0
            },
            token?.toOpaque()
        )

        guard status == DC_STATUS_SUCCESS, let data = deviceData else {
            token?.release()
            // The C function sets the output on every success, so the
            // fallback only guards against that contract being broken.
            throw DeviceError(status: status) ?? .other(status.rawValue)
        }

        return data
    }

    /// The family and model to parse an open device's dives with.
    ///
    /// Once a download has started, this is the model the computer reports
    /// about itself, because some names only narrow the model down. Until then,
    /// or if libdivecomputer does not list the reported model, it is the one
    /// the device was opened as.
    /// - Returns: `nil` only if the device's family is not a `DeviceFamily`
    public static func identity(of device: UnsafeMutablePointer<device_data_t>) -> (family: DeviceFamily, model: UInt32)? {
        guard let opened = device.pointee.descriptor,
              let family = DeviceFamily(dcFamily: dc_descriptor_get_type(opened)) else { return nil }

        let reported = device.pointee.devinfo.model
        var listed: OpaquePointer?
        if device.pointee.have_devinfo != 0,
           find_descriptor_by_model(&listed, family.asDCFamily, reported) == DC_STATUS_SUCCESS {
            dc_descriptor_free(listed)
            return (family, reported)
        }
        return (family, dc_descriptor_get_model(opened))
    }

    /// Closes and frees a device returned by `openDevice`, including its BLE
    /// stream.
    ///
    /// Blocks: some drivers exchange a shutdown command with the device over
    /// BLE. Call off the main thread, and before disconnecting the peripheral
    /// at the CoreBluetooth level. Must not run while the device is in use
    /// elsewhere — for example during `dc_device_foreach` on another thread.
    /// Everything is freed whatever the result, and `device` must not be
    /// used — or closed again — afterwards.
    ///
    /// - Returns: `nil` if the driver closed cleanly, otherwise why its
    ///   shutdown failed.
    @discardableResult
    public static func closeDevice(_ device: UnsafeMutablePointer<device_data_t>) -> DeviceError? {
        let cancellation = device.pointee.cancel_userdata
        defer {
            if let cancellation { Unmanaged<DeviceCancellation>.fromOpaque(cancellation).release() }
        }
        return DeviceError(status: close_ble_device(device))
    }
}
