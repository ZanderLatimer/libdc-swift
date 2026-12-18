# Changelog
All notable changes to LibDCSwift will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-17
The first release of this fork, with its own version numbers. Changes since
upstream's 1.4.1.

### Changed
- Requires iOS 18 or macOS 15 and Swift 6.2, and builds in Swift 6 mode
- `GenericParser.parseDiveData` takes the dive's fingerprint and requires the
  context argument
- `DiveEvent` is a kind with a phase and value, and covers every event type
- Profile points carry every tank's pressure and every oxygen sensor's reading
- `DiveData` has a fingerprint in place of a random identifier, and values the
  computer did not report are `nil`
- `supportedModels` is read from libdivecomputer, and equality includes the name
- An open device keeps its own BLE manager until it is closed
- `openDevice` throws `DeviceError`

### Added
- `DeviceConfiguration.closeDevice`
- `DeviceConfiguration.identity(of:)`, the model to parse an open device's dives with
- `DeviceCancellation`, to stop an open or download from any thread
- `DeviceLog`, which receives diagnostics from the package and the drivers
- Optional BLE manager methods for timeouts, purging, direct reads and access
  codes, as Cressi, Aqualung i330R and Apeks DSX computers need
- `Equatable`, `Hashable`, `Codable` and `Sendable` dive models
- Halcyon Symbios, and the Cressi and Halcyon Bluetooth service identifiers

### Fixed
- Memory overrun when a notification was larger than the driver's buffer
- The BLE stream was freed twice when a device closed
- Profile readings were one sample late, and the last sample was lost
- Computers were identified as another model, some with the wrong driver
- The computer's own dive time, depths and time zone were ignored
- Tank pressure, PPO2 and setpoint were repeated after a Shearwater lost them
- Dates that do not exist were turned into other dates
- Shearwater: one dive was left out of a download for every dive deleted on the
  computer, a Tern's dates ignored its time zone, and positions without a
  satellite fix were reported
- Suunto and Divesoft: messages sent back to back could be lost
- Ratio: every sample was lost with firmware 5.2.11 or later
- Mares: one dive without a profile ended the download
- Halcyon: the dive mode, dive time and headings were wrong, and more than 10
  tanks overwrote memory
- Divesoft setpoints and headings, Geo Air gases, and Apeks DSX helium and water
  type were wrong
- Aqualung i330R and Apeks DSX: damaged packets are asked for again
- Damaged Suunto, Mares and Scubapro dives could be read past their end
- A heading was repeated on every point after the one it was recorded at
- Damaged dives could use all memory, read past their end, or produce a tank
  that cannot be saved as JSON

### Removed
- Bluetooth scanning, the download manager and the SwiftUI layer
- `createParser`, `setupContext` and `cleanupContext`

## [1.4.1] - 2025-12-08
### Added
- Shearwater Avelo support (log parsing and device handling)
- Shearwater Peregrine support
- Seac Screen support

### Fixed
- `platform.h` unused macro definition for compatibility across toolchains

## [1.4.0] - 2025-05-08
### Added
- Halcyon Symbios: full support for downloading dive logs
- Cressi Archimede: protocol support for dive log retrieval
- Mares Sirius (new firmware/version): compatibility updates
- Mares Puck Lite: support for downloading dives
- BLE filter scan operation (thanks to @jtreml)

### Notes
- Release tag: `v1.4.0` (commit `af7ddb6`)
- Released by @latishab

## [1.3.0] - 2025-01-05
### Changed
- Improved device name normalization using libdivecomputer's descriptor system
- Removed manual device name parsing in favor of libdivecomputer's built-in filters

## [1.2.1] - 2025-01-04
### Changed
- Fixed type-casting in BLEManager

## [1.2.0] - 2025-01-04
### Changed
- Removed bridging header (as it is not supported in SPM) due to conflicts with client code using the package

## [1.1.0] - 2025-01-03
### Added
- Active download state preservation during background operations
- Improved UI state restoration when returning to device view
- Enhanced download progress tracking

## [1.0.0] - 2025-01-03
### Added
- Initial release of LibDCSwift
- Core BLE functionality in BLEManager.swift
- Dive computer communication bridge (LibDCBridge)
- Integration with libdivecomputer (Clibdivecomputer)
- Basic dive log retrieval functionality
- Models for device configuration and dive data
- Generic parser for dive computer data
- Logging system

### Components
#### LibDCSwift
- Logger implementation
- BLE management system
- Device configuration handling
- Dive data models
- Stored device management
- Sample data processing
- Dive data view model
- Generic parser implementation
- Dive log retrieval system

#### LibDCBridge
- C bridge implementation (configuredc.c)
- BLE bridge implementation (BLEBridge.m)
- Objective-C bridging header

#### Clibdivecomputer
- Core libdivecomputer integration
- Custom header configurations
- Source implementations

### Dependencies
- iOS 15.0+
- macOS 12.0+
- Swift 5.10

[1.1.0]: https://github.com/latishab/LibDCSwift/releases/tag/1.1.0
[1.0.0]: https://github.com/latishab/LibDCSwift/releases/tag/1.0.0
[1.2.0]: https://github.com/latishab/LibDCSwift/releases/tag/1.2.0
[1.2.1]: https://github.com/latishab/LibDCSwift/releases/tag/1.2.1
[1.3.0]: https://github.com/latishab/LibDCSwift/releases/tag/1.3.0
[1.4.0]: https://github.com/latishab/LibDCSwift/releases/tag/1.4.0
[1.4.1]: https://github.com/latishab/LibDCSwift/releases/tag/1.4.1
[0.1.0]: https://github.com/ZanderLatimer/libdc-swift/releases/tag/v0.1.0
[Unreleased]: https://github.com/ZanderLatimer/libdc-swift/compare/v0.1.0...HEAD
