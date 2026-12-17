import XCTest
import Clibdivecomputer
import LibDCBridge

@testable import LibDCSwift

// MARK: - Device Identification Tests

/// Intent: The advertised Bluetooth name is all Diver has to go on when it
/// first meets a dive computer. The name decides which driver talks to the
/// hardware, so a wrong match means speaking the wrong protocol to a real
/// device, and a missing one hides a computer the package could support.

final class DeviceIdentificationTests: XCTestCase {

    /// The "Vendor Product", family and model a name resolves to, or nil.
    private func identify(_ name: String) -> (product: String, family: dc_family_t, model: UInt32)? {
        var descriptor: OpaquePointer?
        guard find_descriptor_by_name(&descriptor, name) == DC_STATUS_SUCCESS, let descriptor else { return nil }
        defer { dc_descriptor_free(descriptor) }
        let vendor = String(cString: dc_descriptor_get_vendor(descriptor))
        let product = String(cString: dc_descriptor_get_product(descriptor))
        return ("\(vendor) \(product)", dc_descriptor_get_type(descriptor), dc_descriptor_get_model(descriptor))
    }

    private func assertIdentifies(_ table: [(name: String, product: String, family: dc_family_t, model: UInt32)],
                                  file: StaticString = #filePath, line: UInt = #line) {
        for row in table {
            let found = identify(row.name)
            XCTAssertEqual(found?.product, row.product, "Product for '\(row.name)'", file: file, line: line)
            XCTAssertEqual(found?.family, row.family, "Family for '\(row.name)'", file: file, line: line)
            XCTAssertEqual(found?.model, row.model, "Model for '\(row.name)'", file: file, line: line)
        }
    }

    /// Intent: Models within a brand share the start of their names, so the
    /// longer name must win — a Peregrine is not a Peregrine TX.
    func testShearwaterNamesResolveToTheirOwnModel() {
        assertIdentifies([
            ("Petrel", "Shearwater Petrel 2", DC_FAMILY_SHEARWATER_PETREL, 3),
            ("Petrel 3", "Shearwater Petrel 3", DC_FAMILY_SHEARWATER_PETREL, 10),
            ("Perdix", "Shearwater Perdix", DC_FAMILY_SHEARWATER_PETREL, 5),
            ("Perdix 2", "Shearwater Perdix 2", DC_FAMILY_SHEARWATER_PETREL, 11),
            ("NERD", "Shearwater Nerd", DC_FAMILY_SHEARWATER_PETREL, 4),
            ("NERD 2", "Shearwater Nerd 2", DC_FAMILY_SHEARWATER_PETREL, 7),
            ("Teric", "Shearwater Teric", DC_FAMILY_SHEARWATER_PETREL, 8),
            ("Peregrine", "Shearwater Peregrine", DC_FAMILY_SHEARWATER_PETREL, 9),
            ("Peregrine TX", "Shearwater Peregrine TX", DC_FAMILY_SHEARWATER_PETREL, 13),
            ("Tern", "Shearwater Tern", DC_FAMILY_SHEARWATER_PETREL, 12),
        ])
    }

    func testOtherBrandNamesResolveToTheirOwnModel() {
        assertIdentifies([
            ("EON Steel", "Suunto EON Steel", DC_FAMILY_SUUNTO_EONSTEEL, 0),
            ("EON Steel Black", "Suunto EON Steel Black", DC_FAMILY_SUUNTO_EONSTEEL, 3),
            ("EON Core", "Suunto EON Core", DC_FAMILY_SUUNTO_EONSTEEL, 1),
            ("Suunto D5", "Suunto D5", DC_FAMILY_SUUNTO_EONSTEEL, 2),
            ("G2", "Scubapro G2", DC_FAMILY_UWATEC_SMART, 0x32),
            ("G2 TEK", "Scubapro G2 TEK", DC_FAMILY_UWATEC_SMART, 0x31),
            ("HUD", "Scubapro G2 HUD", DC_FAMILY_UWATEC_SMART, 0x42),
            ("Galileo 3", "Scubapro G3", DC_FAMILY_UWATEC_SMART, 0x34),
            ("Aladin", "Scubapro Aladin Sport Matrix", DC_FAMILY_UWATEC_SMART, 0x17),
            ("A1", "Scubapro Aladin A1", DC_FAMILY_UWATEC_SMART, 0x25),
            ("A2", "Scubapro Aladin A2", DC_FAMILY_UWATEC_SMART, 0x28),
            ("Luna 2.0 AI", "Scubapro Luna 2.0 AI", DC_FAMILY_UWATEC_SMART, 0x50),
            ("Luna 2.0", "Scubapro Luna 2.0", DC_FAMILY_UWATEC_SMART, 0x51),
            ("Mares Genius", "Mares Genius", DC_FAMILY_MARES_ICONHD, 0x1C),
            ("Quad Ci", "Mares Quad Ci", DC_FAMILY_MARES_ICONHD, 0x31),
            ("Quad2", "Mares Quad 2", DC_FAMILY_MARES_ICONHD, 0x32),
            ("Puck4", "Mares Puck 4", DC_FAMILY_MARES_ICONHD, 0x35),
            ("Puck Lite", "Mares Puck Lite", DC_FAMILY_MARES_ICONHD, 0x35),
            ("Puck Pro Ultra", "Mares Puck Pro Ultra", DC_FAMILY_MARES_ICONHD, 0x35),
            ("Puck Pro EZ", "Mares Puck Pro EZ", DC_FAMILY_MARES_ICONHD, 0x35),
            ("Puck Air 2", "Mares Puck Air 2", DC_FAMILY_MARES_ICONHD, 0x2D),
            ("Puck", "Mares Puck 4", DC_FAMILY_MARES_ICONHD, 0x35),
            ("OSTC 2-12345", "Heinrichs Weikamp OSTC 2", DC_FAMILY_HW_OSTC3, 0x11),
            ("OSTC 4-12345", "Heinrichs Weikamp OSTC 4", DC_FAMILY_HW_OSTC3, 0x3B),
            ("OSTC 5-12345", "Heinrichs Weikamp OSTC 5", DC_FAMILY_HW_OSTC3, 0x3B),
            ("COSMIQ", "Deepblu Cosmiq+", DC_FAMILY_DEEPBLU_COSMIQ, 0),
            ("S1-0042", "Oceans S1", DC_FAMILY_OCEANS_S1, 0),
            ("Freedom", "Divesoft Freedom", DC_FAMILY_DIVESOFT_FREEDOM, 19),
            ("Liberty", "Divesoft Liberty", DC_FAMILY_DIVESOFT_FREEDOM, 10),
            ("CARESIO_12345", "Cressi Cartesio", DC_FAMILY_CRESSI_GOA, 1),
            ("GOA_12345", "Cressi Goa", DC_FAMILY_CRESSI_GOA, 2),
            ("EXCURSION", "Deep Six Excursion", DC_FAMILY_DEEPSIX_EXCURSION, 0),
        ])
    }

    /// Intent: With the two tests above, this covers every row of the name
    /// table, so a row that names a product libdivecomputer lacks is caught.
    func testRemainingNamesResolveToTheirOwnModel() {
        assertIdentifies([
            ("Predator", "Shearwater Predator", DC_FAMILY_SHEARWATER_PREDATOR, 2),
            ("G3", "Scubapro G3", DC_FAMILY_UWATEC_SMART, 0x34),
            ("Sirius", "Mares Sirius", DC_FAMILY_MARES_ICONHD, 0x2F),
            ("Leonardo", "Cressi Leonardo 2.0", DC_FAMILY_CRESSI_GOA, 3),
            ("Donatello", "Cressi Donatello", DC_FAMILY_CRESSI_GOA, 4),
            ("Michelangelo", "Cressi Michelangelo", DC_FAMILY_CRESSI_GOA, 5),
            ("Neon", "Cressi Neon", DC_FAMILY_CRESSI_GOA, 9),
            ("Nepto", "Cressi Nepto", DC_FAMILY_CRESSI_GOA, 10),
            ("OSTC 3-12345", "Heinrichs Weikamp OSTC Plus", DC_FAMILY_HW_OSTC3, 0x13),
            ("OSTC s#12345", "Heinrichs Weikamp OSTC Sport", DC_FAMILY_HW_OSTC3, 0x12),
            ("OSTC s 12345", "Heinrichs Weikamp OSTC Sport", DC_FAMILY_HW_OSTC3, 0x12),
            ("McLean Extreme", "McLean Extreme", DC_FAMILY_MCLEAN_EXTREME, 0),
            ("DiveComputer", "Tecdiving DiveComputer.eu", DC_FAMILY_TECDIVING_DIVECOMPUTEREU, 0),
            ("DS123456", "Ratio iX3M 2021 GPS Easy", DC_FAMILY_DIVESYSTEM_IDIVE, 0x61),
            ("IX5M123456", "Ratio iX3M 2021 GPS Easy", DC_FAMILY_DIVESYSTEM_IDIVE, 0x61),
            ("RATIO-123456", "Ratio iX3M 2021 GPS Easy", DC_FAMILY_DIVESYSTEM_IDIVE, 0x61),
            ("Crest-CR4", "Crest CR-4", DC_FAMILY_DEEPSIX_EXCURSION, 0),
            ("CENTAURI", "Genesis Centauri", DC_FAMILY_DEEPSIX_EXCURSION, 0),
            ("ALPHA", "Scorpena Alpha", DC_FAMILY_DEEPSIX_EXCURSION, 0),
        ])
        // The adapter older Mares computers share says nothing about the model
        XCTAssertEqual(identify("Mares bluelink pro")?.family, DC_FAMILY_MARES_ICONHD)
    }

    /// Intent: Pelagic-built computers advertise two letters that spell out the
    /// model number, then a serial number. The letters also decide the driver:
    /// an i330R ("GD") uses a different protocol from an i770R ("FQ").
    func testPelagicNamesResolveToTheModelTheyEncode() {
        assertIdentifies([
            ("FQ001124", "Aqualung i770R", DC_FAMILY_OCEANIC_ATOM2, 0x4651),
            ("FH001124", "Aqualung i300C", DC_FAMILY_OCEANIC_ATOM2, 0x4648),
            ("FS001124", "Oceanic Geo 4.0", DC_FAMILY_OCEANIC_ATOM2, 0x4653),
            ("GD001124", "Aqualung i330R", DC_FAMILY_PELAGIC_I330R, 0x4744),
            ("GA001124", "Apeks DSX", DC_FAMILY_PELAGIC_I330R, 0x4741),
        ])
    }

    /// Intent: Cressi and Halcyon also encode the model number in the name.
    func testCressiAndHalcyonNamesResolveToTheModelTheyEncode() {
        assertIdentifies([
            ("2_1a2b", "Cressi Goa", DC_FAMILY_CRESSI_GOA, 2),
            ("a_1a2b", "Cressi Nepto", DC_FAMILY_CRESSI_GOA, 10),
            ("H01ABC", "Halcyon Symbios HUD", DC_FAMILY_HALCYON_SYMBIOS, 1),
            ("H07ABC", "Halcyon Symbios Handset", DC_FAMILY_HALCYON_SYMBIOS, 7),
            ("2407070001", "Halcyon Symbios Handset", DC_FAMILY_HALCYON_SYMBIOS, 7),
        ])
    }

    /// Intent: The short codes are common fragments of other products' names.
    /// Containing one is not enough to be a dive computer.
    func testNamesThatMerelyContainAShortCodeAreRejected() {
        for name in ["MODEL A1X", "SOUNDBAR A2", "My G2 Speaker", "LG G3", "HUDSON", "ADS-7", "DSLR", "TV S1", "xPerdixx"] {
            XCTAssertNil(identify(name), "'\(name)' is not a dive computer")
        }
    }

    /// Intent: Every row of the name table must name a product libdivecomputer
    /// knows. A row that does not is skipped silently, and the name then
    /// resolves to the first model of the brand instead.
    func testDisplayNameMatchesTheIdentifiedProduct() {
        XCTAssertEqual(DeviceConfiguration.getDeviceDisplayName(from: "NERD 2"), "Shearwater Nerd 2")
        XCTAssertEqual(DeviceConfiguration.getDeviceDisplayName(from: "Peregrine"), "Shearwater Peregrine")
    }

    // MARK: - Swift mapping

    /// Intent: Every Bluetooth LE computer libdivecomputer can drive must be
    /// representable in Swift. One that is not is indistinguishable from "not
    /// a dive computer".
    func testEveryBLEFamilyHasASwiftCase() {
        var iterator: OpaquePointer?
        XCTAssertEqual(dc_descriptor_iterator_new(&iterator, nil), DC_STATUS_SUCCESS)
        defer { dc_iterator_free(iterator) }

        var descriptor: OpaquePointer?
        while dc_iterator_next(iterator, &descriptor) == DC_STATUS_SUCCESS {
            guard let current = descriptor,
                  dc_descriptor_get_transports(current) & DC_TRANSPORT_BLE.rawValue != 0 else { continue }
            let product = String(cString: dc_descriptor_get_product(current))
            XCTAssertNotNil(DeviceConfiguration.DeviceFamily(dcFamily: dc_descriptor_get_type(current)),
                            "\(product) has no DeviceFamily case")
        }
    }

    func testHalcyonIsIdentifiedInSwift() {
        let found = DeviceConfiguration.fromName("H07ABC")
        XCTAssertEqual(found?.family.asDCFamily, DC_FAMILY_HALCYON_SYMBIOS)
        XCTAssertEqual(found?.model, 7)
    }

    // MARK: - Supported models

    /// Intent: A picker built from the list must show every entry. Entries that
    /// compare equal are silently dropped by a `Set` or a `ForEach` keyed on
    /// the value.
    func testSupportedModelsAreAllDistinct() {
        XCTAssertEqual(Set(DeviceConfiguration.supportedModels).count, DeviceConfiguration.supportedModels.count)
    }

    /// Intent: Two products can share a model number. They are still different
    /// entries to the user choosing one.
    func testModelsDifferingOnlyByNameAreNotEqual() {
        let petrel = DeviceConfiguration.ComputerModel(name: "Petrel", family: .shearwaterPetrel, modelID: 3)
        let petrel2 = DeviceConfiguration.ComputerModel(name: "Petrel 2", family: .shearwaterPetrel, modelID: 3)
        XCTAssertNotEqual(petrel, petrel2)
    }

    /// Intent: The list promises Bluetooth support, so each entry must be a
    /// product libdivecomputer can reach over Bluetooth LE.
    func testEverySupportedModelHasABluetoothLEDescriptor() {
        for model in DeviceConfiguration.supportedModels {
            var iterator: OpaquePointer?
            XCTAssertEqual(dc_descriptor_iterator_new(&iterator, nil), DC_STATUS_SUCCESS)
            defer { dc_iterator_free(iterator) }

            var descriptor: OpaquePointer?
            var reachable = false
            while dc_iterator_next(iterator, &descriptor) == DC_STATUS_SUCCESS {
                guard let current = descriptor else { continue }
                if dc_descriptor_get_type(current) == model.family.asDCFamily,
                   dc_descriptor_get_model(current) == model.modelID,
                   dc_descriptor_get_transports(current) & DC_TRANSPORT_BLE.rawValue != 0 {
                    reachable = true
                }
            }
            XCTAssertTrue(reachable, "\(model.name) has no Bluetooth LE descriptor")
        }
    }
}

// MARK: - Identification Argument Tests

/// Intent: These are exported C functions, so a caller can pass anything. A
/// missing argument must come back as an error code, not crash the app.

final class IdentificationNullSafetyTests: XCTestCase {

    func testFindDescriptorByNameRejectsNullArguments() {
        var descriptor: OpaquePointer?
        XCTAssertEqual(find_descriptor_by_name(&descriptor, nil), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(find_descriptor_by_name(nil, "Perdix 2"), DC_STATUS_INVALIDARGS)
    }

    func testFindDescriptorByModelRejectsNullOutput() {
        XCTAssertEqual(find_descriptor_by_model(nil, DC_FAMILY_SHEARWATER_PETREL, 11), DC_STATUS_INVALIDARGS)
    }

    func testGetDeviceInfoFromNameRejectsNullArguments() {
        var family = DC_FAMILY_NULL
        var model: UInt32 = 0
        XCTAssertEqual(get_device_info_from_name(nil, &family, &model), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(get_device_info_from_name("Perdix 2", nil, &model), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(get_device_info_from_name("Perdix 2", &family, nil), DC_STATUS_INVALIDARGS)
    }

    func testGetFormattedDeviceNameRejectsNullName() {
        XCTAssertNil(get_formatted_device_name(nil))
    }

    func testCreateParserRejectsNullArguments() {
        var parser: OpaquePointer?
        let bytes: [UInt8] = [0]
        XCTAssertEqual(create_parser_for_device(nil, nil, DC_FAMILY_SHEARWATER_PETREL, 11, bytes, 1), DC_STATUS_INVALIDARGS)
        XCTAssertEqual(create_parser_for_device(&parser, nil, DC_FAMILY_SHEARWATER_PETREL, 11, nil, 1), DC_STATUS_INVALIDARGS)
    }
}
