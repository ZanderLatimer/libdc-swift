# libdc-swift

A Swift package for talking to dive computers over Bluetooth Low Energy. It
wraps the C library [libdivecomputer](https://www.libdivecomputer.org/), which
knows each computer's protocol, and turns downloaded dives into Swift values.

This is a personal fork of
[deepsealabs/libdc-swift](https://github.com/deepsealabs/libdc-swift), made for
one app. It has been cut down to the C library, a bridge and a parser. It does
no scanning, connecting or storing, and has no user interface: the app does that
and gives the package a connection to use.

## Requirements

iOS 18 or macOS 15, and Swift 6.2.

## Use

The app supplies an object conforming to `CoreBluetoothManagerProtocol`, which
reads from and writes to an already connected `CBPeripheral`. The protocol's
header describes each method. The optional ones are needed by some computers:

| Method | Needed for |
|---|---|
| `setReadTimeout(_:)` | Retrying lost packets, and noticing quickly that a computer has gone |
| `purgeReceivedData()` | Recovering cleanly after an error |
| `readCharacteristic(_:)` | Cressi |
| `requestPINCode()`, `storedAccessCode()`, `storeAccessCode(_:)` | Aqualung i330R and Apeks DSX |

Every call below blocks, so run the whole session in one task away from the
main thread.

```swift
import Clibdivecomputer
import Foundation
import LibDCBridge
import LibDCBridge.CoreBluetoothManagerProtocol
import LibDCSwift

/// Downloads every dive, newest first, with a count of any that could not be
/// parsed.
func downloadDives(
    name: String, address: String,
    using manager: any CoreBluetoothManagerProtocol,
    cancellation: DeviceCancellation
) throws -> (dives: [DiveData], unreadable: Int) {
    final class Download {
        let family: DeviceConfiguration.DeviceFamily
        let device: UnsafeMutablePointer<device_data_t>
        var dives: [DiveData] = []
        var unreadable = 0

        init(family: DeviceConfiguration.DeviceFamily, device: UnsafeMutablePointer<device_data_t>) {
            self.family = family
            self.device = device
        }
    }

    guard let (family, model) = DeviceConfiguration.fromName(name) else {
        throw DeviceConfiguration.DeviceError.unsupported
    }

    setBLEManager(manager)
    let device = try DeviceConfiguration.openDevice(
        name: name, deviceAddress: address,
        family: family.asDCFamily, model: model, cancellation: cancellation
    )
    defer { DeviceConfiguration.closeDevice(device) }

    let download = Download(family: family, device: device)
    let status = withExtendedLifetime(download) {
        dc_device_foreach(device.pointee.device, { data, size, fingerprint, fingerprintSize, userdata in
            guard let data, let userdata else { return 0 }
            let download = Unmanaged<Download>.fromOpaque(userdata).takeUnretainedValue()
            let dive = try? GenericParser.parseDiveData(
                family: download.family,
                // What the computer says it is, which its name may not
                model: download.device.pointee.devinfo.model,
                diveNumber: download.dives.count + 1,
                diveData: data, dataSize: Int(size),
                fingerprint: fingerprint.map { Data(bytes: $0, count: Int(fingerprintSize)) },
                context: download.device.pointee.context
            )
            if let dive {
                download.dives.append(dive)
            } else {
                download.unreadable += 1
            }
            return 1 // Carry on with the next dive; 0 stops
        }, Unmanaged.passUnretained(download).toOpaque())
    }

    if let error = DeviceConfiguration.DeviceError(status: status) { throw error }
    return (download.dives, download.unreadable)
}
```

A dive's `fingerprint` together with the computer's serial number
(`device.pointee.devinfo.serial`) identifies it across downloads. To fetch only
new dives, set `lookup_fingerprint` on the opened device.

Nothing is logged unless `DeviceLog.setHandler` is called.

## Development

```bash
swift test
```

Add `--sanitize=address` after changing anything in `Sources/LibDCBridge`.

## Licence

GNU Lesser General Public License 2.1; see [LICENSE](LICENSE). Originally
written by Latisha and the deepsealabs contributors, on top of libdivecomputer
by Jef Driesen.
