import XCTest
import LibDCSwift

// MARK: - Public Initialiser Tests

/// Intent: Diver imports this package without `@testable`, so it can only
/// construct a public type through a `public init`. A struct's memberwise
/// initialiser is internal, and the rest of the suite uses `@testable import`,
/// which hides the problem (LDC-004). This file deliberately uses a plain
/// `import`, so it sees exactly what Diver sees: if a public model type loses
/// its public initialiser, this file stops compiling.

final class PublicInitialiserTests: XCTestCase {

    /// Diver builds `ComputerModel`s for test doubles, SwiftUI previews and
    /// user-selected models that are not in `supportedModels`.
    func testComputerModelCanBeConstructedOutsideTheModule() {
        let model = DeviceConfiguration.ComputerModel(name: "Shearwater Petrel 2",
                                                      family: .shearwaterPetrel, modelID: 3)

        XCTAssertEqual(model.name, "Shearwater Petrel 2")
        XCTAssertEqual(model.family, .shearwaterPetrel)
        XCTAssertEqual(model.modelID, 3)
    }

    /// A model Diver restores from its own storage must match the entry it was
    /// saved from, including its identifier, or a saved selection is lost.
    func testConstructedModelEqualsTheSupportedEntry() {
        let model = DeviceConfiguration.ComputerModel(name: "Shearwater Petrel 2",
                                                      family: .shearwaterPetrel, modelID: 3)

        let entry = DeviceConfiguration.supportedModels.first { $0 == model }
        XCTAssertEqual(entry?.id, model.id)
    }
}
